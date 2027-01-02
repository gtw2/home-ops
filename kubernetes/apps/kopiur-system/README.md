# kopiur

Backs up the apps' volumes every hour, with Kopia, to one repository on tank. An
app joins with `components/kopiur/backup`.

## How backups are found

Kopia files every backup under `<app>@<namespace>:/data`. The names come from
`identityDefaults` in `kopiur/repository/clusterrepository.yaml`, and the path
from `sourcePathOverride` in the component. If any of the three changes, backups
start a new history without an error, and a restore no longer finds the old one.

Two more things fail quietly:

- **The wrong user.** The backup job must run as the owner of the data
  (`KOPIUR_PUID`, by default 1000). Otherwise it can succeed with an empty backup.
- **Maintenance.** It needs `kopiur-system` in the list of allowed namespaces.
  Without it, deleted backups never free their space.

## The index

Connecting gets slow when the index has many files, and Kopia warns above 1000.
It can merge them only once an "epoch" is over, and with hourly backups of every
app about 92 files an hour are added. A 24-hour epoch left 2800 to 4400 files, so
`minDuration` is 4 hours. Kopiur suggests 6, which would still be above 1000.
