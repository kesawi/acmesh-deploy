# acmesh-deploy

Deploy hooks for the [acme.sh](https://github.com/acmesh-official/acme.sh) shell script.

| Script | Deploys a certificate to |
| --- | --- |
| `dockermulti.sh` | Running Docker containers labelled `sh.acme.autoload.domain` |
| `plex.sh` | [Plex Media Server](https://www.plex.tv/) |
| `unms.sh` | [Ubiquiti UISP/UNMS](https://uisp.com/) |
| `webmin.sh` | [Webmin](https://webmin.com/) |

## Requirements

- acme.sh with a certificate already issued
- `dockermulti.sh`: the user running acme.sh must be able to run `docker`
- `dockermulti.sh` (`p12` containers) and `plex.sh`: `openssl`

## Installation

Copy the scripts you want into the `deploy` folder of your acme.sh installation (by default `~/.acme.sh/deploy/`).

## Usage

Export any settings you need, then deploy:

```bash
export DEPLOY_DOCKERMULTI_CONTAINER_P12PASS='xxxxxxxxxx'
acme.sh --deploy -d example.com --deploy-hook dockermulti
```

> [!WARNING]
> `--deploy-hook` **replaces** the list of hooks saved for the domain. To use more than one, list them all, for example `--deploy-hook dockermulti,webmin`.

The hooks run again automatically when the certificate renews. Settings are saved in the domain's acme.sh configuration file, so you only need to export them once, or again to change them.

Passwords are saved in that file either as plain text or base64 encoded, **not encrypted**. Protect it accordingly.

## Settings

### dockermulti

| Variable | Required | Purpose |
| --- | --- | --- |
| `DEPLOY_DOCKERMULTI_CONTAINER_P12PASS` | For `p12` containers | Password for the generated PKCS12 file |

Everything else is set with container labels, each starting `sh.acme.autoload.`:

| Label | Purpose |
| --- | --- |
| `domain` | The certificate's main domain (the first `-d`), matched exactly |
| `certtype` | Which files to create (see below) |
| `certpath` | Folder in the container (default `/config`) |
| `certuser`, `certgroup` | Owner of the files (optional, set both or neither) |
| `certumask` | File mode, such as `600` (optional; a mode, despite the name) |

For a wildcard certificate issued as `*.example.com`, set `domain` to `*.example.com`, not the service's hostname.

`certuser` and `certgroup` need `chown`, and `certumask` needs `chmod`, inside the container.

| `certtype` | Filename labels needed | Contents |
| --- | --- | --- |
| `p12` | `p12name` | PKCS12 file |
| `ca` | `keyname`, `certname`, `caname` | Separate files |
| `all` | `keyname`, `certname`, `caname`, `fullchainname` | Separate files |
| `cert` | `keyname`, `certname` | Separate files |
| `fullchain` | `keyname`, `fullchainname` | Separate files |
| `bundledchain` | `bundlename` | Key and full chain in one file |
| `bundledcert` | `bundlename` | Key and certificate in one file |
| `bundledca` | `bundlename` | Key and CA certificate in one file |
| `crashplan` | `keyname`, `fullchainname`, `bundlename` | Key, full chain, and both bundled ([see below](#crashplan)) |

Docker Compose example:

```yaml
services:
  myapp:
    image: example/myapp
    labels:
      sh.acme.autoload.domain: example.com
      sh.acme.autoload.certtype: fullchain
      sh.acme.autoload.certpath: /config/certs
      sh.acme.autoload.keyname: privkey.pem
      sh.acme.autoload.fullchainname: fullchain.pem
```

The folder in `certpath` must already exist in the container. Each matching container is **restarted** after its files are copied. Stopped containers are skipped.

#### crashplan

This type is for the [jlesage/crashplan-pro](https://github.com/jlesage/docker-crashplan-pro) image, which needs the certificate in two layouts at once: separate files for HTTPS access to its web interface, and a combined file for encrypted VNC connections. No other type creates both.

| Label | File the image expects in `/config/certs` | Used for |
| --- | --- | --- |
| `keyname` | `web-privkey.pem` | HTTPS private key |
| `fullchainname` | `web-fullchain.pem` | HTTPS certificate and chain |
| `bundlename` | `vnc-server.pem` | VNC (private key, certificate and chain) |

```yaml
services:
  crashplan:
    image: jlesage/crashplan-pro
    environment:
      SECURE_CONNECTION: "1"
    labels:
      sh.acme.autoload.domain: example.com
      sh.acme.autoload.certtype: crashplan
      sh.acme.autoload.certpath: /config/certs
      sh.acme.autoload.keyname: web-privkey.pem
      sh.acme.autoload.fullchainname: web-fullchain.pem
      sh.acme.autoload.bundlename: vnc-server.pem
```

If the container cannot read the files, set `certuser` and `certgroup` to match its `USER_ID` and `GROUP_ID`.

### plex

| Variable | Required | Purpose |
| --- | --- | --- |
| `DEPLOY_PLEX_P12PASS` | Yes | Password for the generated PFX file |
| `DEPLOY_PLEX_CERT_LIBRARY` | Yes | Existing folder for `<domain>.pfx` that Plex can access |
| `DEPLOY_PLEX_RELOAD` | Recommended | Command that restarts Plex, such as `docker restart plex` |

A new PFX file is readable only by the user running acme.sh. After the first deployment, set its ownership or permissions so that Plex can read it; later deployments keep them. In Plex, set the custom certificate location and password to match.

### unms

The script copies the certificate files, then runs `unms-cli refresh-certificate`. UISP must already be set up to use a custom certificate, which this script does not do; see [Ubiquiti's instructions](https://help.uisp.com/hc/en-us/articles/22590983176087).

| Variable | Default |
| --- | --- |
| `DEPLOY_UNMS_DIR` | `/home/unms/data/cert` |
| `DEPLOY_UNMS_CERTNAME` | `custom.crt` |
| `DEPLOY_UNMS_KEYNAME` | `custom.key` |
| `DEPLOY_UNMS_CA` | `ca.crt` |
| `DEPLOY_UNMS_FULLCHAIN` | `fullchain.crt` |
| `DEPLOY_UNMS_CMD` | `/home/unms/app/unms-cli refresh-certificate` |

The filenames must match the ones UISP is set up to read. Check `SSL_CERT`, `SSL_CERT_KEY` and `SSL_CERT_CA` in `/home/unms/app/unms.conf`, then set the matching variables:

```bash
export DEPLOY_UNMS_CERTNAME='example.com.crt'     # SSL_CERT
export DEPLOY_UNMS_KEYNAME='example.com.key'      # SSL_CERT_KEY
export DEPLOY_UNMS_CA='example.com-ca.crt'        # SSL_CERT_CA
acme.sh --deploy -d example.com --deploy-hook unms
```

### webmin

| Variable | Default |
| --- | --- |
| `DEPLOY_WEBMIN_DIR` | `/etc/webmin` |
| `DEPLOY_WEBMIN_CERTNAME` | `miniserv.pem` (key and certificate) |
| `DEPLOY_WEBMIN_CA` | `intermediate.crt` |
| `DEPLOY_WEBMIN_CONF` | `miniserv.conf` (its `extracas` line is updated) |
| `DEPLOY_WEBMIN_CMD` | `service webmin restart` |

## Changes

See the [changelog](CHANGELOG.md).

## Feedback

Please raise [issues](https://github.com/kesawi/acmesh-deploy/issues) for bugs, and use [discussions](https://github.com/kesawi/acmesh-deploy/discussions) for general questions and comments.

## Licence

Copyright (C) 2025-2026 Kesawi

These scripts are free software: you can redistribute them and/or modify them under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

They are distributed in the hope that they will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See [LICENSE](LICENSE) for the full text.

SPDX-License-Identifier: `GPL-3.0-or-later`
