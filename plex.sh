#!/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2025-2026 Kesawi
#
# plex.sh - deploy a certificate to Plex Media Server
#
# Install: copy this script into acme.sh's deploy folder (default ~/.acme.sh/deploy/).
# Usage:
#   export DEPLOY_PLEX_P12PASS='xxxxxxxxxx'
#   export DEPLOY_PLEX_CERT_LIBRARY='/var/lib/plexmediaserver'
#   export DEPLOY_PLEX_RELOAD='systemctl restart plexmediaserver'
#   acme.sh --deploy -d example.com --deploy-hook plex
#
# WARNING: --deploy-hook replaces the list of hooks saved for the domain. To use
# more than one, list them all, e.g. --deploy-hook plex,<other>
#
# Settings are saved in the domain's configuration file and reused at renewal.
# Full documentation: https://github.com/kesawi/acmesh-deploy#readme
#
# DEPLOY_PLEX_P12PASS       required: password for the generated PFX file
# DEPLOY_PLEX_CERT_LIBRARY  required: existing folder that Plex can read
# DEPLOY_PLEX_RELOAD        recommended: command that restarts Plex, such as
#                           'docker restart plex'
#
# The file is <domain>.pfx in that folder. In Plex, set the custom certificate
# location and password to match. A new file is readable only by the user running
# acme.sh, so after the first deployment set ownership or permissions so that Plex
# can read it (these are kept on later deployments).

# Global variables (either set here by uncommenting or in the environment before calling this script)

# Your PFX file password/key
#export DEPLOY_PLEX_P12PASS='<password>'

# The location that you want to deploy the certificate to that your Plex Media Server can access
# If using docker, then the example below assumes the container volume /config is mapped to /var/lib/plexmediaserver
#export DEPLOY_PLEX_CERT_LIBRARY='/var/lib/plexmediaserver'

# The command to restart your Plex Media Server (if using docker then you can use 'docker restart plexcontainername')
#export DEPLOY_PLEX_RELOAD='systemctl restart plexmediaserver'


#### Do not edit below this line ####

plex_deploy() {
	_cdomain="$1"
	_ckey="$2"
	_ccert="$3"
	_cca="$4"
	_cfullchain="$5"

	_debug _cdomain "$_cdomain"
	_debug _ckey "$_ckey"
	_debug _ccert "$_ccert"
	_debug _cca "$_cca"
	_debug _cfullchain "$_cfullchain"

	_getdeployconf DEPLOY_PLEX_P12PASS
	_getdeployconf DEPLOY_PLEX_CERT_LIBRARY
	_getdeployconf DEPLOY_PLEX_RELOAD

	_secure_debug2 DEPLOY_PLEX_P12PASS "$DEPLOY_PLEX_P12PASS"
	_debug2 DEPLOY_PLEX_CERT_LIBRARY "$DEPLOY_PLEX_CERT_LIBRARY"
	_debug2 DEPLOY_PLEX_RELOAD "$DEPLOY_PLEX_RELOAD"

	_reload_cmd=$DEPLOY_PLEX_RELOAD

	if [ -z "$DEPLOY_PLEX_P12PASS" ]; then
		_err "DEPLOY_PLEX_P12PASS is not set"
		return 1
	fi

	# Check if certificate deployment path exists
	if [ ! -d "$DEPLOY_PLEX_CERT_LIBRARY" ]; then
		_err "Plex certificate deployment path doesn't exist"
		return 1
	fi

	# Flag to track errors
	ERROR_FLAG=false

	DEPLOY_P12_FILE="$DEPLOY_PLEX_CERT_LIBRARY/$_cdomain.pfx"
	
	_import_pkcs12="$(_mktemp)"
	# Not using _toPkcs, which would overwrite the domain's saved PFX password
	set --
	[ -s "$_cca" ] && set -- -certfile "$_cca"
	if ! ${ACME_OPENSSL_BIN:-openssl} pkcs12 -export -out "$_import_pkcs12" -inkey "$_ckey" -in "$_ccert" "$@" -passout env:DEPLOY_PLEX_P12PASS; then
		_err "Error generating PFX file"
		rm -f "$_import_pkcs12"
		return 1
	fi
	cp "$_import_pkcs12" "$DEPLOY_P12_FILE" || { _err "Error copying PFX file"; ERROR_FLAG=true; }
	rm -f "$_import_pkcs12"

	# Restart Plex Media Server if no errors encountered
	if [ "$ERROR_FLAG" = false ]; then
		_info "Reloading Plex Media Server (this may take some time): $_reload_cmd"
		if eval "$_reload_cmd"; then
			_info "Reload success!"
		else
			ERROR_FLAG=true
			_err "Reload error"
			return 1
		fi
	fi

	# Check if any errors occurred during processing
	if [ "$ERROR_FLAG" = true ]; then
		_err "Plex Media Server deploy script failed with errors."
		return 1
	fi

	# Successful, so save all (non-default) config:
	_savedeployconf DEPLOY_PLEX_P12PASS "$DEPLOY_PLEX_P12PASS"
	_savedeployconf DEPLOY_PLEX_CERT_LIBRARY "$DEPLOY_PLEX_CERT_LIBRARY"
	_savedeployconf DEPLOY_PLEX_RELOAD "$DEPLOY_PLEX_RELOAD"

	return 0

}