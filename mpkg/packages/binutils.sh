mpkg_inherit gnucommon

MPKG_TITLE="GNU Binutils"
MPKG_DESC="Assembler, linker and object-file tools"
MPKG_PROBE_CMD="ld"
MPKG_REQUIRES_CMD=(cc make)
# What a compiler does not bring with it everywhere: the seed compiler
# (packages/zig-cc.sh) has no nm, no strip and no assembler.
MPKG_PROVIDES_CMD=(nm strip as)

# gprofng's libraries are linked with -Wl,-lrt, which the compiler driver has
# to pass on to the linker; zig cc refuses it ("unsupported linker arg").
# Where the compiler does, binutils is built without gprofng.
mpkg_configure() {
    local probe="${MPKG_WORK}/binutils-lrt-probe"
    if ! printf 'int main(void) { return 0; }\n' \
            | ${CC:-cc} -x c - -o "${probe}" -Wl,-lrt >/dev/null 2>&1; then
        mpkg::step "this compiler does not pass -Wl,-lrt on: building without gprofng"
        MPKG_CONFIGURE_FLAGS+=(--disable-gprofng)
    fi
    rm -f "${probe}"
    mpkg_super configure
}
