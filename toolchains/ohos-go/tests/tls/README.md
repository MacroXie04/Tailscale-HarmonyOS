# TLS

A target `c-shared` artifact must be inspected for AArch64 TLS relocations and
then loaded and executed on an OHOS device. Static ELF inspection is necessary
evidence, but it cannot prove that the platform dynamic loader and Go runtime
agree on TLS allocation and thread initialization.
