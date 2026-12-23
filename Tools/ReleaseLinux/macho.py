"""Reads just enough of Apple static libraries to tell their architectures and platform."""
import struct
import sys

FAT_MAGIC = 0xCAFEBABE
MACHO_64 = b"\xcf\xfa\xed\xfe"
LC_BUILD_VERSION = 0x32
CPU = {0x01000007: "x86_64", 0x0100000C: "arm64"}
# LC_BUILD_VERSION platform -> (SupportedPlatform, SupportedPlatformVariant)
PLATFORM = {1: ("macos", None), 2: ("ios", None), 7: ("ios", "simulator")}


def fail(message):
    sys.exit(f"{sys.argv[0].rsplit('/', 1)[-1]} (Linux stand-in): {message}")


def _archives(data):
    """The thin archives in a library, universal or not."""
    if struct.unpack(">I", data[:4])[0] == FAT_MAGIC:
        for i in range(struct.unpack(">I", data[4:8])[0]):
            _, _, offset, size, _ = struct.unpack(">5I", data[8 + 20 * i : 28 + 20 * i])
            yield data[offset : offset + size]
    else:
        yield data


def _objects(archive):
    """The Mach-O objects in an archive; its symbol table and LLVM bitcode members are left out."""
    if archive[:8] != b"!<arch>\n":
        fail("not a static library")
    at = 8
    while at + 60 <= len(archive):
        header = archive[at : at + 60]
        size = int(header[48:58])
        name_length = int(header[3:16]) if header[:3] == b"#1/" else 0  # BSD long names
        start = at + 60
        if archive[start + name_length : start + name_length + 4] == MACHO_64:
            yield archive[start + name_length : start + size]
        at = start + size + size % 2


def cpu_of(path):
    """The (cputype, cpusubtype) of a library built for one architecture."""
    archives = list(_archives(path.read_bytes()))
    found = {struct.unpack("<II", obj[4:12]) for obj in _objects(archives[0])}
    if len(archives) != 1 or len(found) != 1:
        fail(f"expected one architecture in {path}, found {sorted(found)}")
    return found.pop()


def inspect(path):
    """([architecture names], platform, platform variant) of a library."""
    cpus, platforms = set(), set()
    for archive in _archives(path.read_bytes()):
        for obj in _objects(archive):
            cpu, _, _, commands = struct.unpack("<IIII", obj[4:20])
            cpus.add(CPU.get(cpu) or fail(f"unknown CPU {cpu:#x} in {path}"))
            at = 32
            for _ in range(commands):
                command, size = struct.unpack("<II", obj[at : at + 8])
                if command == LC_BUILD_VERSION:
                    platforms.add(struct.unpack("<I", obj[at + 8 : at + 12])[0])
                at += size
    if len(platforms) != 1 or not platforms <= PLATFORM.keys():
        fail(f"expected one known platform in {path}, found {sorted(platforms)}")
    return sorted(cpus), *PLATFORM[platforms.pop()]
