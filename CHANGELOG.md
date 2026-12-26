# Changelog

All notable changes to these scripts are listed here, newest first.

## 2026-12-26

### Changed

- `dockermulti.sh`: the PKCS12 file is only generated when `DEPLOY_DOCKERMULTI_CONTAINER_P12PASS` is set. `p12` containers are reported as an error without it.
- `plex.sh`: now generates the PFX file itself, and requires `DEPLOY_PLEX_P12PASS`.
- `unms.sh`: the default command is now `/home/unms/app/unms-cli refresh-certificate`, instead of `service unms restart`. A saved `DEPLOY_UNMS_CMD` still takes precedence.
- Rewrote each script's header so it can be used on its own: example command, hook list warning and settings. Corrected typos.
- Clarified domain matching for wildcard certificates, the tools needed inside containers, that UISP must already be set up for a custom certificate, and that the filenames must match its settings.
- Rewrote the README, including why the `crashplan` type exists, and added SPDX and copyright lines to each script.

### Fixed

- `webmin.sh`: syntax error that stopped the script loading (since 2025-01-29).
- `webmin.sh`: the `extracas=` key was lost when updating an existing line.
- `plex.sh`: the certificate was never copied.
- `plex.sh`: misspelt example path.
- `dockermulti.sh`: the PKCS12 password was not saved, so renewals could not use it.
- `dockermulti.sh`: a missing filename label was reported as success.
- `dockermulti.sh`: a failed `chmod` or `chown` stopped the container from being restarted.
- `dockermulti.sh`: paths containing spaces broke `chmod` and `chown`.
- `dockermulti.sh`: a warning is now shown when no running container matches.

### Security

- `webmin.sh`: the file holding the private key is now set to mode 600.
- `dockermulti.sh`, `plex.sh`: the password is hidden in debug logs, and deploying no longer overwrites the domain's saved PFX password.
- `dockermulti.sh`: private keys are no longer written to a fixed file in `/tmp`, and temporary files are removed.

## 2025-12-14

### Added

- `dockermulti.sh`: set file ownership and permissions with the `certuser`, `certgroup` and `certumask` container labels.

## 2025-01-29

### Changed

- All scripts use acme.sh's `_info` and `_err` functions, with clearer instructions.

## 2025-01-28

### Added

- Initial release of `dockermulti.sh`, `plex.sh`, `unms.sh` and `webmin.sh`.
