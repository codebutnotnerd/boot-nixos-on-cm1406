import sys
from pathlib import Path
import lief

def elf_hash(name):
    h = 0
    for c in name.encode():
        h = (h << 4) + c
        g = h & 0xF0000000
        if g:
            h ^= g >> 24
            h &= ~g
    return h & 0xFFFFFFFF

def aux_of(req):
    getter = getattr(req, "get_auxiliary_symbols", None)
    return list(getter()) if getter else list(req.auxiliary_symbols)

def has_relr(binary):
    tag = getattr(lief.ELF.DynamicEntry, "TAG", None) or lief.ELF.DYNAMIC_TAGS
    return binary.has(tag.RELR)

src, dst = sys.argv[1:3]
binary = lief.ELF.parse(src)
if binary is None or not has_relr(binary):
    sys.exit("libmali has no DT_RELR sections; this copy cannot be patched")
requirements = {r.name: r for r in binary.symbols_version_requirement}
libc = requirements.get("libc.so.6")
if libc is None:
    sys.exit("libmali has no libc.so.6 version requirement")
if any(a.name == "GLIBC_ABI_DT_RELR" for a in aux_of(libc)):
    sys.exit("GLIBC_ABI_DT_RELR is already present")
used = {a.other for r in requirements.values() for a in aux_of(r)}
aux = lief.ELF.SymbolVersionAuxRequirement()
aux.name = "GLIBC_ABI_DT_RELR"
aux.hash = elf_hash(aux.name)
aux.flags = 0
aux.other = max(used) + 1
add = getattr(libc, "add_auxiliary_requirement", None) or libc.add_aux_requirement
add(aux)
Path(dst).parent.mkdir(parents=True, exist_ok=True)
binary.write(dst)
