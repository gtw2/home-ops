# ocis

## S3 Configuration

oCIS stores its data in Garage: the `ocis-data` bucket, with the `ocis-key`
access key stored in the 1Password item `garage-ocis`. Creating the bucket and
key is covered in [the Garage readme](../garage/readme.md#buckets-and-keys).

## Virus scanning

clamav (`clamav/`) scans every upload before anyone can see or sync it. Files
that were already stored are not scanned.

| Case | What happens |
| --- | --- |
| A virus is found | The file is deleted |
| clamav is down, or a scan fails | The upload waits. ocis tries 14 times over about 22 hours and then drops it. It is never released unscanned |
| Larger than `ANTIVIRUS_MAX_SCAN_SIZE` | Released without a scan |

Keep `ANTIVIRUS_MAX_SCAN_SIZE` (1000MiB) below clamd's `StreamMaxLength` (1024M).
A file between the two would count as a failed scan, and the upload would be
dropped after 22 hours.

ocis does not start its scanner or its mail service by default, hence
`OCIS_ADD_RUN_SERVICES`.
