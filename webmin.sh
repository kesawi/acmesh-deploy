#!/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2025-2026 Kesawi
#
# webmin.sh - deploy a certificate to a local Webmin server
#
# Install: copy this script into acme.sh's deploy folder (default ~/.acme.sh/deploy/).
# Usage:
#   acme.sh --deploy -d example.com --deploy-hook webmin
#
# WARNING: --deploy-hook replaces the list of hooks saved for the domain. To use
# more than one, list them all, e.g. --deploy-hook webmin,<other>
#
# Settings are saved in the domain's configuration file and reused at renewal.
# Full documentation: https://github.com/kesawi/acmesh-deploy#readme
#
# Writes the key and certificate to one file (mode 600) and the CA certificate to
# another, sets the extracas line in miniserv.conf, then restarts Webmin.

# Global variables (either set here by uncommenting or in the environment before calling this script) 

#export DEPLOY_WEBMIN_DIR="/etc/webmin" # defaults to /etc/webmin
#export DEPLOY_WEBMIN_CERTNAME="miniserv.pem" # defaults to miniserv.pem
#export DEPLOY_WEBMIN_CA="intermediate.crt" # defaults to intermediate.crt
#export DEPLOY_WEBMIN_CMD="service webmin restart" # defaults to service webmin restart
#export DEPLOY_WEBMIN_CONF="miniserv.conf" # defaults to miniserv.conf


########  Do not edit below this line #####################

#domain keyfile certfile cafile fullchain
webmin_deploy() {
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

  #Setting defaults
  _getdeployconf DEPLOY_WEBMIN_DIR
  if [ -z "$DEPLOY_WEBMIN_DIR" ]; then
    _target_directory="/etc/webmin"
  else
    _target_directory="$DEPLOY_WEBMIN_DIR"
    _savedeployconf DEPLOY_WEBMIN_DIR "$DEPLOY_WEBMIN_DIR"
  fi
  _debug2 DEPLOY_WEBMIN_DIR "$_target_directory"

  _getdeployconf DEPLOY_WEBMIN_CERTNAME
  if [ -z "$DEPLOY_WEBMIN_CERTNAME" ]; then
    _target_certificate="miniserv.pem"
  else
    _target_certificate="$DEPLOY_WEBMIN_CERTNAME"
    _savedeployconf DEPLOY_WEBMIN_CERTNAME "$DEPLOY_WEBMIN_CERTNAME"
  fi
  _debug2 DEPLOY_WEBMIN_CERTNAME "$_target_certificate"

  _getdeployconf DEPLOY_WEBMIN_CA
  if [ -z "$DEPLOY_WEBMIN_CA" ]; then
    _target_ca="intermediate.crt"
  else
    _target_ca="$DEPLOY_WEBMIN_CA"
    _savedeployconf DEPLOY_WEBMIN_CA "$DEPLOY_WEBMIN_CA"
  fi
  _debug2 DEPLOY_WEBMIN_CA "$_target_ca"

  _getdeployconf DEPLOY_WEBMIN_CMD
  if [ -z "$DEPLOY_WEBMIN_CMD" ]; then
    _target_cmd="service webmin restart"
  else
    _target_cmd="$DEPLOY_WEBMIN_CMD"
    _savedeployconf DEPLOY_WEBMIN_CMD "$DEPLOY_WEBMIN_CMD"
  fi
  _debug2 DEPLOY_WEBMIN_CMD "$_target_cmd"

  _getdeployconf DEPLOY_WEBMIN_CONF
  if [ -z "$DEPLOY_WEBMIN_CONF" ]; then
    _target_conf="miniserv.conf"
  else
    _target_conf="$DEPLOY_WEBMIN_CONF"
    _savedeployconf DEPLOY_WEBMIN_CONF "$DEPLOY_WEBMIN_CONF"
  fi
  _debug2 DEPLOY_WEBMIN_CONF "$_target_conf"


  # copy overwrite existing certificate
  _info "Copying webmin certificate files to $_target_directory"
  # the file holds the private key, so keep it readable by its owner only
  (umask 077 && cat "$_ckey" "$_ccert" > "$_target_directory/$_target_certificate") &&
    chmod 600 "$_target_directory/$_target_certificate"
  _err_code="$?"
  if [ "$_err_code" != "0" ]; then
    _err "Error: Failed to copy private key to $_target_directory/$_target_certificate"
    return $_err_code
  fi  
  # copy intermediate certificate
  cp "$_cca" "$_target_directory/$_target_ca"
  _err_code="$?"
  if [ "$_err_code" != "0" ]; then
    _err "Error: Failed to copy webmin CA certificate key to $_target_directory/$_target_ca"
    return $_err_code
  fi  
  
  # check for intermediate string setting in Webmin configuration file and update/add
  _info "Checking for intermediate certificate string in Webmin configuration file and updating/adding"
  if grep -q "^extracas=" "$_target_directory/$_target_conf"; then
	  _info "Updating intermediate certificate string in Webmin configuration file"
    sed -i "s|^extracas=.*|extracas=$_target_directory/$_target_ca|" "$_target_directory/$_target_conf"
    _err_code="$?"
    if [ "$_err_code" != "0" ]; then
      _err "Error: Failed to update intermediate certificate string in Webmin configuration file"
    return $_err_code
  fi  
  else
    _info "Adding intermediate certificate string to Webmin configuration file"
    echo "extracas=$_target_directory/$_target_ca" >> "$_target_directory/$_target_conf"
    _err_code="$?"
    if [ "$_err_code" != "0" ]; then
        _err "Error: Failed to update intermediate certificate string in Webmin configuration file"
    return $_err_code
	fi
  fi

  # restart webmin
  _info "Restarting webmin"
  $_target_cmd
  _err_code="$?"
  if [ "$_err_code" != "0" ]; then
    _err "Error code $_err_code returned from restarting webmin"
  fi

  return $_err_code

}
