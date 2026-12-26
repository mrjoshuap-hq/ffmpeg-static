#!/usr/bin/env python3
"""Generate a static dlopen stub library from a shared library.

The stub lets a mostly-static FFmpeg binary start without libva installed and
load the host libva / libva-drm at runtime when VA-API is used.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path


def die(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def defined_symbols(so_path: Path) -> tuple[list[str], list[str]]:
    try:
        output = subprocess.check_output(
            ["nm", "-D", "--defined-only", str(so_path)],
            text=True,
        )
    except (OSError, subprocess.CalledProcessError) as exc:
        die(f"nm failed for {so_path}: {exc}")

    functions: list[str] = []
    objects: list[str] = []
    for line in output.splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        kind = parts[-2]
        name = parts[-1]
        # Keep the default version of versioned symbols such as
        # vaCreateSurfaces@@VA_API_0.33.0, and drop the version tag.
        if "@" in name:
            if "@@" not in name:
                continue
            name = name.split("@@", 1)[0]
        if name.startswith("_") or not name.replace("_", "").isalnum():
            continue
        if kind in {"T", "W", "t", "w"}:
            functions.append(name)
        elif kind in {"D", "B", "R", "V", "d", "b", "r", "v"}:
            objects.append(name)
    return sorted(set(functions)), sorted(set(objects))


def write_loader(path: Path, soname: str, functions: list[str], objects: list[str]) -> None:
    lines = [
        "#define _GNU_SOURCE",
        "#include <dlfcn.h>",
        "#include <stdio.h>",
        "#include <stdlib.h>",
        "",
        f'static const char *implib_soname = "{soname}";',
        "static void *implib_handle;",
        "",
        "static void implib_load(void) {",
        "    if (implib_handle) {",
        "        return;",
        "    }",
        "    implib_handle = dlopen(implib_soname, RTLD_LAZY | RTLD_LOCAL);",
        "    if (!implib_handle) {",
        '        fprintf(stderr, "error: unable to runtime-load %s: %s\\n", implib_soname, dlerror());',
        "        abort();",
        "    }",
        "}",
        "",
    ]
    for name in functions:
        lines.extend(
            [
                f"void *implib_resolve_{name}(void) {{",
                "    void *sym;",
                "    implib_load();",
                f'    sym = dlsym(implib_handle, "{name}");',
                "    if (!sym) {",
                f'        fprintf(stderr, "error: missing symbol {name} in %s: %s\\n", implib_soname, dlerror());',
                "        abort();",
                "    }",
                "    return sym;",
                "}",
                "",
            ]
        )
    for name in objects:
        lines.extend(
            [
                f"void *{name};",
                f"void implib_bind_{name}(void) {{",
                "    implib_load();",
                f'    {name} = dlsym(implib_handle, "{name}");',
                "}",
                "",
            ]
        )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_trampolines_x86_64(path: Path, functions: list[str]) -> None:
    lines = ["    .text"]
    for name in functions:
        lines.extend(
            [
                f"    .globl {name}",
                f"    .type {name}, @function",
                f"{name}:",
                "    pushq %rbp",
                "    movq %rsp, %rbp",
                "    pushq %rdi",
                "    pushq %rsi",
                "    pushq %rdx",
                "    pushq %rcx",
                "    pushq %r8",
                "    pushq %r9",
                "    subq $128, %rsp",
                "    movdqu %xmm0, 0(%rsp)",
                "    movdqu %xmm1, 16(%rsp)",
                "    movdqu %xmm2, 32(%rsp)",
                "    movdqu %xmm3, 48(%rsp)",
                "    movdqu %xmm4, 64(%rsp)",
                "    movdqu %xmm5, 80(%rsp)",
                "    movdqu %xmm6, 96(%rsp)",
                "    movdqu %xmm7, 112(%rsp)",
                f"    call implib_resolve_{name}",
                "    movdqu 0(%rsp), %xmm0",
                "    movdqu 16(%rsp), %xmm1",
                "    movdqu 32(%rsp), %xmm2",
                "    movdqu 48(%rsp), %xmm3",
                "    movdqu 64(%rsp), %xmm4",
                "    movdqu 80(%rsp), %xmm5",
                "    movdqu 96(%rsp), %xmm6",
                "    movdqu 112(%rsp), %xmm7",
                "    addq $128, %rsp",
                "    popq %r9",
                "    popq %r8",
                "    popq %rcx",
                "    popq %rdx",
                "    popq %rsi",
                "    popq %rdi",
                "    popq %rbp",
                "    jmp *%rax",
                f"    .size {name}, .-{name}",
                "",
            ]
        )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_trampolines_aarch64(path: Path, functions: list[str]) -> None:
    lines = ["    .text"]
    for name in functions:
        lines.extend(
            [
                f"    .globl {name}",
                f"    .type {name}, %function",
                f"{name}:",
                "    stp x29, x30, [sp, #-16]!",
                "    mov x29, sp",
                "    stp x0, x1, [sp, #-16]!",
                "    stp x2, x3, [sp, #-16]!",
                "    stp x4, x5, [sp, #-16]!",
                "    stp x6, x7, [sp, #-16]!",
                "    stp q0, q1, [sp, #-32]!",
                "    stp q2, q3, [sp, #-32]!",
                "    stp q4, q5, [sp, #-32]!",
                "    stp q6, q7, [sp, #-32]!",
                f"    bl implib_resolve_{name}",
                "    mov x16, x0",
                "    ldp q6, q7, [sp], #32",
                "    ldp q4, q5, [sp], #32",
                "    ldp q2, q3, [sp], #32",
                "    ldp q0, q1, [sp], #32",
                "    ldp x6, x7, [sp], #16",
                "    ldp x4, x5, [sp], #16",
                "    ldp x2, x3, [sp], #16",
                "    ldp x0, x1, [sp], #16",
                "    ldp x29, x30, [sp], #16",
                "    br x16",
                f"    .size {name}, .-{name}",
                "",
            ]
        )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--shared-lib", required=True, help="Path to the real shared library")
    parser.add_argument("--soname", required=True, help="Runtime soname passed to dlopen")
    parser.add_argument("--output", required=True, help="Output static library path")
    parser.add_argument("--workdir", required=True, help="Directory for generated sources")
    parser.add_argument(
        "--symbol-prefix",
        default="",
        help="Only stub symbols that start with this prefix",
    )
    args = parser.parse_args()

    so_path = Path(args.shared_lib)
    if not so_path.is_file():
        die(f"shared library not found: {so_path}")

    machine = os.uname().machine
    workdir = Path(args.workdir)
    workdir.mkdir(parents=True, exist_ok=True)

    functions, objects = defined_symbols(so_path)
    if args.symbol_prefix:
        functions = [name for name in functions if name.startswith(args.symbol_prefix)]
        objects = [name for name in objects if name.startswith(args.symbol_prefix)]
    if not functions:
        die(f"no exported functions found in {so_path}")

    loader_c = workdir / "loader.c"
    tramp_s = workdir / "trampolines.S"
    write_loader(loader_c, args.soname, functions, objects)
    if machine in {"x86_64", "amd64"}:
        write_trampolines_x86_64(tramp_s, functions)
    elif machine in {"aarch64", "arm64"}:
        write_trampolines_aarch64(tramp_s, functions)
    else:
        die(f"unsupported architecture for implib stubs: {machine}")

    loader_o = workdir / "loader.o"
    tramp_o = workdir / "trampolines.o"
    subprocess.check_call(["cc", "-fPIC", "-c", str(loader_c), "-o", str(loader_o)])
    subprocess.check_call(["cc", "-fPIC", "-c", str(tramp_s), "-o", str(tramp_o)])
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        output.unlink()
    subprocess.check_call(["ar", "rcs", str(output), str(loader_o), str(tramp_o)])
    print(f"wrote {output} with {len(functions)} runtime-loaded symbols from {args.soname}")


if __name__ == "__main__":
    main()
