# SPDX-License-Identifier: MIT
"""Compile a foreign Mojo consumer against a verified installed USD package."""
from std.collections import ImmSpan, List, Optional
from std.ffi import CStringSpan, c_int, external_call
from std.memory import Pointer
from std.origin import ImmAnyOrigin
from std.os import getenv, makedirs
from std.os.path import basename, dirname, isdir, isfile, join, realpath
from std.sys import CompilationTarget, argv
from launcher_manifest import Manifest, read_manifest
from launcher_sha import sha256_file


def active_prefix() raises -> String:
    var prefix = getenv("CONDA_PREFIX")
    if prefix:
        return realpath(prefix)
    for folder in getenv("PATH").split(":"):
        var directory = String(folder) if folder else "."
        if isfile(join(directory, "mojo")):
            return dirname(realpath(directory))
    raise Error("Activate the matching Mojo and OpenUSD environment")


def compiler_version() raises -> String:
    # A fixed command only; no supplied path or argument is interpolated.
    var command = String("mojo --version")
    var mode = String("r")
    var handle = external_call[
        "popen", Optional[Pointer[NoneType, MutUntrackedOrigin]]
    ](command.as_c_string_span(), mode.as_c_string_span())
    if not handle:
        raise Error("Cannot query active Mojo compiler")
    var result = List[UInt8](length=4096, fill=0)
    var count = external_call["fread", Int](
        result.unsafe_ptr(), 1, len(result), handle.value()
    )
    var status = external_call["pclose", c_int](handle.value())
    if status != 0 or count <= 0 or count >= len(result):
        raise Error("Cannot query active Mojo compiler")
    return String(String(from_utf8=ImmSpan(result)[:count]).strip())


def read_text(path: String) raises -> String:
    with open(path, "r") as stream:
        return stream.read()


def macro_value(text: String, key: String) raises -> String:
    for line in text.split("\n"):
        var tokens = List[String]()
        for token in String(line).replace("\t", " ").split(" "):
            if token:
                tokens.append(String(token))
        if len(tokens) >= 3 and tokens[0] == "#define" and tokens[1] == key:
            return tokens[2]
    raise Error("Cannot identify SDK version macro: " + key)


def checked_file(root: String, relative: String) raises -> String:
    if not relative or relative.startswith("/"):
        raise Error("Package manifest path escapes its directory")
    for component in relative.split("/"):
        if not component or component == "." or component == "..":
            raise Error("Package manifest path escapes its directory")
    for value in relative.as_bytes():
        if value < 32:
            raise Error("Invalid package manifest path")
    var unresolved = join(root, relative)
    if not isfile(unresolved):
        raise Error("Package integrity mismatch: " + relative)
    var resolved = realpath(unresolved)
    if not resolved.startswith(root + "/"):
        raise Error("Package manifest path escapes its directory")
    if not isfile(resolved):
        raise Error("Package integrity mismatch: " + relative)
    return resolved


def validate(manifest: Manifest, root: String, prefix: String) raises:
    if manifest.field("format", "n") != "1":
        raise Error("Unsupported package manifest format")
    var compiler = compiler_version()
    var required = manifest.field("compiler", "s")
    if compiler != required:
        raise Error(
            "Compiler mismatch: package requires "
            + required
            + "; active "
            + compiler
        )
    comptime system = "darwin" if CompilationTarget.is_macos() else "linux"
    comptime machine = "arm64" if CompilationTarget.is_macos() else "x86_64"
    if (
        manifest.field("system", "s") != system
        or manifest.field("machine", "s") != machine
    ):
        raise Error(
            "Package platform mismatch; use a package built for this host"
        )
    for relative in manifest.files.keys():
        var file = checked_file(root, relative)
        if sha256_file(file) != manifest.files[relative]:
            raise Error("Package integrity mismatch: " + relative)
    if macro_value(
        read_text(join(prefix, "include/pxr/pxr.h")), "PXR_VERSION"
    ) != manifest.field("sdk_version", "n"):
        raise Error(
            "SDK mismatch: package requires OpenUSD "
            + manifest.field("sdk_version", "n")
        )
    if manifest.flag("sdk_materialx") and not (
        isfile(join(prefix, "lib/libusd_usdMtlx.dylib"))
        or isfile(join(prefix, "lib/libusd_usdMtlx.so"))
    ):
        raise Error("This archive requires a MaterialX-enabled OpenUSD SDK")
    var identity = manifest.optional_string("optional_sdk_sha256")
    if identity:
        var file = join(prefix, "usd-mojo-sdk.json")
        if not isfile(file) or sha256_file(file) != identity:
            raise Error("Optional SDK source/patch identity mismatch")


def relative_path(path: String, parent: String) -> String:
    var target = path.split("/")
    var source = parent.split("/")
    var shared = 0
    while (
        shared < len(target)
        and shared < len(source)
        and target[shared] == source[shared]
    ):
        shared += 1
    var components = List[String]()
    for _ in range(shared, len(source)):
        components.append("..")
    for i in range(shared, len(target)):
        components.append(String(target[i]))
    var result = String()
    for i in range(len(components)):
        if i:
            result += "/"
        result += components[i]
    return result if result else "."


def execute(var command: List[String]) raises:
    var pointers = List[Optional[CStringSpan[ImmAnyOrigin]]](
        length=len(command) + 1, fill={}
    )
    for i in range(len(command)):
        pointers[i] = rebind[CStringSpan[ImmAnyOrigin]](
            command[i].as_c_string_span()
        )
    _ = external_call["execvp", c_int](
        command[0].as_c_string_span(), pointers.unsafe_ptr()
    )
    raise Error("Unable to execute Mojo compiler")


def build() raises:
    var args = argv()
    if len(args) < 2:
        raise Error("Missing installed package directory")
    var location = realpath(args[1])
    var source = String()
    var output = String()
    var sdk_prefix = String()
    var materialx_prefix = String()
    var includes = List[String]()
    var materialx = False
    var imaging = False
    var i = 2
    while i < len(args):
        var option = args[i]
        if option == "--help" or option == "-h":
            print(
                "Usage: usd-mojo-build SOURCE -o OUTPUT [--sdk-prefix PATH] [-I"
                " PATH] [--imaging] [--materialx --materialx-prefix PATH]"
            )
            return
        if option == "--imaging":
            imaging = True
        elif option == "--materialx":
            materialx = True
        elif option.startswith("-"):
            i += 1
            if i == len(args):
                raise Error("Missing option value: " + option)
            if (option == "-o" or option == "--output") and not output:
                output = args[i]
            elif option == "--sdk-prefix" and not sdk_prefix:
                sdk_prefix = args[i]
            elif option == "--materialx-prefix" and not materialx_prefix:
                materialx_prefix = args[i]
            elif option == "-I" or option == "--include":
                includes.append(args[i])
            else:
                raise Error("Unknown or repeated option: " + option)
        elif not source:
            source = option
        else:
            raise Error("Expected exactly one source file")
        i += 1
    if not source or not output:
        raise Error("Usage: usd-mojo-build SOURCE -o OUTPUT")
    var runtime = active_prefix()
    sdk_prefix = realpath(
        sdk_prefix if sdk_prefix else getenv("USD_MOJO_SDK_PREFIX", runtime)
    )
    if not materialx_prefix:
        materialx_prefix = getenv("USD_MOJO_MATERIALX_PREFIX")
    var manifest = read_manifest(join(location, "manifest.json"))
    var layout = manifest.optional_string("layout")
    if layout and layout != "conda":
        raise Error("Unsupported package layout")
    var conda = layout == "conda"
    var root = dirname(dirname(location)) if conda else location
    validate(manifest, root, sdk_prefix)
    comptime extension = ".dylib" if CompilationTarget.is_macos() else ".so"
    var module = (
        "lib/mojo/usd_mojo.mojoc" if conda else "include/usd_mojo.mojoc"
    )
    if (
        module not in manifest.files
        or String("lib/libusd_mojo_bridge", extension) not in manifest.files
    ):
        raise Error("Package manifest is missing a core component")
    if imaging and not manifest.flag("imaging"):
        raise Error("This package was built without optional Hydra imaging")
    if materialx:
        if (
            manifest.optional_string("materialx") != "1.39.5"
            or not materialx_prefix
        ):
            raise Error(
                "Use a MaterialX-enabled archive and --materialx-prefix"
            )
        var header = read_text(
            join(materialx_prefix, "include/MaterialXCore/Generated.h")
        )
        if (
            macro_value(header, "MATERIALX_MAJOR_VERSION") != "1"
            or macro_value(header, "MATERIALX_MINOR_VERSION") != "39"
            or macro_value(header, "MATERIALX_BUILD_VERSION") != "5"
        ):
            raise Error("MaterialX SDK version mismatch")
        if String("lib/libusd_mojo_materialx", extension) not in manifest.files:
            raise Error("Package manifest is missing the MaterialX library")
    if (
        imaging
        and String("lib/libusd_mojo_imaging", extension) not in manifest.files
    ):
        raise Error("Package manifest is missing the Hydra library")
    for i in range(len(includes)):
        if not isdir(includes[i]):
            raise Error(
                "Dependency include directory does not exist: " + includes[i]
            )
        includes[i] = realpath(includes[i])
    var parent = dirname(output)
    makedirs(parent if parent else ".", exist_ok=True)
    parent = realpath(parent if parent else ".")
    output = join(parent, basename(output))
    var library = join(root, "lib")
    var command: List[String] = [
        "mojo",
        "build",
        "--Werror",
        "-O3",
        "-I",
        join(root, "lib/mojo" if conda else "include"),
        "-Xlinker",
        "-L" + library,
        "-Xlinker",
        "-lusd_mojo_bridge",
        "-Xlinker",
        "-L" + join(sdk_prefix, "lib"),
    ]
    if materialx:
        command.append("-Xlinker")
        command.append("-lusd_mojo_materialx")
    if imaging:
        command.append("-Xlinker")
        command.append("-lusd_mojo_imaging")
    comptime if not CompilationTarget.is_macos():
        command.append("-Xlinker")
        command.append("--disable-new-dtags")
    comptime origin = "@executable_path" if CompilationTarget.is_macos() else "$ORIGIN"
    var rpaths: List[String] = [
        String(origin) + "/" + relative_path(realpath(library), parent),
        join(sdk_prefix, "lib"),
        join(runtime, "lib"),
    ]
    if materialx_prefix:
        rpaths.append(join(realpath(materialx_prefix), "lib"))
    var seen = List[String]()
    for rpath in rpaths:
        if rpath not in seen:
            seen.append(rpath)
            command.append("-Xlinker")
            command.append("-rpath")
            command.append("-Xlinker")
            command.append(rpath)
    for include in includes:
        command.append("-I")
        command.append(include)
    command.append(realpath(source))
    command.append("-o")
    command.append(output)
    execute(command^)


def main():
    try:
        build()
    except e:
        var message = String("usd-mojo: ", e, "\n")
        _ = external_call["write", Int](
            c_int(2), message.as_bytes().unsafe_ptr(), message.byte_length()
        )
        external_call["exit", NoneType](c_int(2))
