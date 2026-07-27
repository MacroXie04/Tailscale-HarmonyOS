# c-shared

The host runner builds `engine/go/probe` as a shared library and resolves every
public symbol dynamically. The OHOS gate additionally requires an AArch64
OHOS ELF inspection and a successful device load; a Linux-tagged proxy build
does not satisfy this category.
