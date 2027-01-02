# rook-ceph

Ceph on the four MS-01 nodes, run by Rook.

## The aes256k cipher

Ceph's old `aes` cipher lets an attacker get around the login
(CVE-2025-30156). Every key here is on `aes256k`, and `allowedCiphers` makes the
mons refuse anything else.

- **A new client** needs an `aes256k` key, or it cannot connect.
- **The CSI keys** need `keyType: aes256k` written out. The chart's default is
  `aes`, and it wins over the cluster's own preference.
- **Going back** takes more than a revert of `allowedCiphers`. If a client is
  locked out, set `mon_auth_emergency_allowed_ciphers` and restart the mons.
- **After a change** the CephCluster is Progressing for a while, and everything
  that depends on it looks not ready in Flux. Judge it by `ceph health`.

## CSI images

Rook does not set them. The CSI operator brings its own tested set, which moves
with each operator update and without a line in the diff. Check the release notes
of `ceph-csi-operator` when Rook is updated.
