# OpenHarmony Go donor patches

Source repository: `https://gitcode.com/openharmony-sig/ohos_golang_go.git`

Donor release: `go1.24.5.ohosv1r1`

Donor commit: `2d8b23f6923100d8c90d8add9299da2c9d032a20`

Official upstream release tag: `go1.24.5`

Official upstream release commit: `9d828e80fa1f3cc52de60428cae446b35b576de8`

OHOS series branch point: `0f5133b742bf61cda6c98b4cd1d313a330f13f32`

These mail-formatted patches preserve each original donor commit, full blob
indexes, authorship, commit message, DCO sign-off, and binary-diff support.
`SERIES` is the logical integration order reconstructed from the donor merge
history.

The two donor commits `c73f50c93a5f8d83a8a925205924c8c6d3593c9d`
and `e9c27230611509842debf6e117838643e378a584` have identical stable patch
IDs (`c28727216957bfb0ec319a87db9a4349debde0fb`). Only the earlier-integrated
`c73f50c…` copy is retained as patch 0009.

Patches 0007 and 0008 are the donor's musl c-archive prerequisite and associated
test enablement. Patches 0008 and 0010 are tests, not runtime production code.

Upstream Go security and maintenance commits merged by the donor after the
OHOS series are intentionally excluded. This patch directory is provenance
evidence, not a substitute for pinning and building the complete donor release
commit. Applying only this series to the branch point would omit those security
backports.
