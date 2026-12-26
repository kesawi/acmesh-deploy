#!/usr/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2025-2026 Kesawi
#
# dockermulti.sh - deploy one certificate to multiple Docker containers
#
# Install: copy this script into acme.sh's deploy folder (default ~/.acme.sh/deploy/).
# Usage:
#   export DEPLOY_DOCKERMULTI_CONTAINER_P12PASS='xxxxxxxxxx'   # only for p12 containers
#   acme.sh --deploy -d example.com --deploy-hook dockermulti
#
# WARNING: --deploy-hook replaces the list of hooks saved for the domain. To use
# more than one, list them all, e.g. --deploy-hook dockermulti,<other>
#
# Settings are saved in the domain's configuration file and reused at renewal.
# Full documentation: https://github.com/kesawi/acmesh-deploy#readme
#
# Every running container whose label sh.acme.autoload.domain exactly matches the
# certificate's main domain (the first -d) gets the files and is restarted. For a
# wildcard certificate issued as *.example.com, the label is *.example.com, not the
# service's hostname. Stopped containers are skipped.
#
# Container labels (each starts sh.acme.autoload.):
#   domain               the certificate's main domain
#   certtype             which files to create (below)
#   certpath             existing folder in the container (default /config)
#   certuser, certgroup  owner of the files (optional, set both or neither)
#   certumask            file mode, e.g. 600 (optional; a mode, despite the name)
# certuser/certgroup need chown, and certumask needs chmod, inside the container.
#
# certtype       filename labels needed                 contents
#   p12          p12name                                PKCS12 file (password required)
#   ca           keyname, certname, caname              separate files
#   all          keyname, certname, caname,             separate files
#                fullchainname
#   cert         keyname, certname                      separate files
#   fullchain    keyname, fullchainname                 separate files
#   bundledchain bundlename                             key + full chain in one file
#   bundledcert  bundlename                             key + certificate in one file
#   bundledca    bundlename                             key + CA certificate in one file
#   crashplan    keyname, fullchainname, bundlename     for jlesage/crashplan-pro, which
#                  needs web-privkey.pem and web-fullchain.pem (HTTPS) and
#                  vnc-server.pem (VNC: key + full chain) in /config/certs

# Global variables (either set here by uncommenting or in the environment before calling this script)
#export DEPLOY_DOCKERMULTI_CONTAINER_P12PASS='xxxxxxxxxx'

### Do not edit below this line ###

# Define the dockermulti_deploy function
dockermulti_deploy() {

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

    _getdeployconf DEPLOY_DOCKERMULTI_CONTAINER_P12PASS

    _secure_debug2 DEPLOY_DOCKERMULTI_CONTAINER_P12PASS "$DEPLOY_DOCKERMULTI_CONTAINER_P12PASS"

    # Flag to track errors
    ERROR_FLAG=false

    # Generate the pkcs12 file, only if a password is set. It is used by containers with certtype p12.
    # Not using acme.sh's _toPkcs, which would overwrite the domain's saved PFX password.
    _import_pkcs12=""
    if [ -n "$DEPLOY_DOCKERMULTI_CONTAINER_P12PASS" ]; then
        _debug "Generate import pkcs12"
        _import_pkcs12="$(_mktemp)"
        set --
        [ -s "$_cca" ] && set -- -certfile "$_cca"
        if ! ${ACME_OPENSSL_BIN:-openssl} pkcs12 -export -out "$_import_pkcs12" -inkey "$_ckey" -in "$_ccert" "$@" -passout env:DEPLOY_DOCKERMULTI_CONTAINER_P12PASS; then
            _err "Error generating pkcs12. Please re-run with --debug and report a bug."
            rm -f "$_import_pkcs12"
            return 1
        fi
        # Save now, so that one failing container doesn't lose the password
        _savedeployconf DEPLOY_DOCKERMULTI_CONTAINER_P12PASS "$DEPLOY_DOCKERMULTI_CONTAINER_P12PASS" "base64"
    fi

    # Private directory for bundled files, which contain the private key
    if ! _bundle_dir="$(mktemp -d)"; then
        _err "Error creating temporary directory"
        rm -f "$_import_pkcs12"
        return 1
    fi
    _bundle="$_bundle_dir/bundle.pem"

    _container_count=0

    # Iterate over running containers with the specified label
    while IFS= read -r container_id; do
        _container_count=$((_container_count + 1))
	#Get container name
	if ! container_name=$(docker inspect --format '{{.Name}}' "$container_id" | tr -d /); then
		_err "Error getting container name for $container_id"
		 ERROR_FLAG=true
            continue
        fi
	
	    _info "Processing container $container_id ($container_name)"

	    # Get the CERTPATH & CERTTPYE label from the container
        if ! CERTPATH_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certpath"}}' "$container_id"); then
            _err "Error getting sh.acme.autoload.certpath for $container_id ($container_name)"
            ERROR_FLAG=true
            continue
        fi
        if ! CERTTYPE_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certtype"}}' "$container_id"); then
            _err "Error getting sh.acme.autoload.certtype for $container_id ($container_name)"
            ERROR_FLAG=true
            continue
        fi
				
        # Use CERTPATH_LABEL or /config if not set
        DESTINATION_PATH="${CERTPATH_LABEL:-/config}"

        # Get USER and GROUP labels
        CERTOWNER_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certuser"}}' "$container_id")
        CERTGROUP_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certgroup"}}' "$container_id")

        # Check USER and GROUP labels for ownership
        if [ -n "$CERTOWNER_LABEL" ] && [ -n "$CERTGROUP_LABEL" ]; then
            CERTSETOWNERSHIP=1
        elif [ -z "$CERTOWNER_LABEL" ] && [ -z "$CERTGROUP_LABEL" ]; then
            CERTSETOWNERSHIP=0
        else
            if [ -z "$CERTOWNER_LABEL" ]; then
                _err "Error: sh.acme.autoload.certuser is missing for $container_id ($container_name), must specify both user and group to change ownership."
            fi
            if [ -z "$CERTGROUP_LABEL" ]; then
                _err "Error: sh.acme.autoload.certgroup is missing for $container_id ($container_name), must specify both user and group to change ownership."
            fi
            ERROR_FLAG=true
            continue
        fi

        # Get UMASK label
        CERTUMASK_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certumask"}}' "$container_id")
        # Check UMASK label format if set
        if [ -n "$CERTUMASK_LABEL" ]; then
            # Validates that CERTUMASK_LABEL is a valid octal permission string (e.g., 755, 0755, 644, 0644)
            # Accepts both 3-digit (e.g., 600) and 4-digit (e.g., 0600) octal formats
            if ! [[ "$CERTUMASK_LABEL" =~ ^0?[0-7]{3}$ ]]; then
            _err "Error: sh.acme.autoload.certumask is malformed for $container_id ($container_name), must be a valid octal value (e.g., 0644 or 644)"
            ERROR_FLAG=true
            continue
            fi
        fi

        # Check that the filename labels needed by this certificate type are set
        case "$CERTTYPE_LABEL" in
            p12) _required="p12name" ;;
            ca) _required="keyname certname caname" ;;
            all) _required="keyname certname caname fullchainname" ;;
            cert) _required="keyname certname" ;;
            fullchain) _required="keyname fullchainname" ;;
            bundledchain | bundledcert | bundledca) _required="bundlename" ;;
            crashplan) _required="keyname fullchainname bundlename" ;;
            *) _required="" ;;
        esac
        _missing=""
        for _label in $_required; do
            if [ -z "$(docker inspect --format="{{index .Config.Labels \"sh.acme.autoload.$_label\"}}" "$container_id")" ]; then
                _err "Error: sh.acme.autoload.$_label is missing for $container_id ($container_name)"
                _missing=1
            fi
        done
        if [ -n "$_missing" ]; then
            ERROR_FLAG=true
            continue
        fi

        # Copy files based on CERTTYPELABEL
        if [ "$CERTTYPE_LABEL" == "p12" ]; then
            # Get P12NAME label
            if ! P12NAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.p12name"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.p12name for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi

            if [ -z "$_import_pkcs12" ]; then
                _err "DEPLOY_DOCKERMULTI_CONTAINER_P12PASS is not set, skipping $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi

            # Copy the _import_pkcs12 file into the container
            docker cp "$_import_pkcs12" "$container_id:$DESTINATION_PATH/$P12NAME_LABEL" || { _err "Error copying PKCS12 file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$P12NAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$P12NAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi

        elif [ "$CERTTYPE_LABEL" == "ca" ]; then
            # Get KEYNAME, CERTNAME, and CANAME labels
            if ! KEYNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.keyname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.keyname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! CERTNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.certname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! CANAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.caname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.caname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi

            # Copy the _ckey, _ccert, and _cca files into the container
            docker cp "$_ckey" "$container_id:$DESTINATION_PATH/$KEYNAME_LABEL" || { _err "Error copying key file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_ccert" "$container_id:$DESTINATION_PATH/$CERTNAME_LABEL" || { _err "Error copying cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_cca" "$container_id:$DESTINATION_PATH/$CANAME_LABEL" || { _err "Error copying ca file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$CERTNAME_LABEL" "$DESTINATION_PATH/$CANAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$CERTNAME_LABEL" "$DESTINATION_PATH/$CANAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi

        elif [ "$CERTTYPE_LABEL" == "all" ]; then
            # Get KEYNAME, CERTNAME, CANAME, and FULLCHAINNAME labels
            if ! KEYNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.keyname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.keyname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! CERTNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.certname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! CANAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.caname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.caname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! FULLCHAINNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.fullchainname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.fullchainname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi

            # Copy the _ckey, _ccert, _cca, and _cfullchain files into the container
            docker cp "$_ckey" "$container_id:$DESTINATION_PATH/$KEYNAME_LABEL" || { _err "Error copying key file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_ccert" "$container_id:$DESTINATION_PATH/$CERTNAME_LABEL" || { _err "Error copying cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_cca" "$container_id:$DESTINATION_PATH/$CANAME_LABEL" || { _err "Error copying ca file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_cfullchain" "$container_id:$DESTINATION_PATH/$FULLCHAINNAME_LABEL" || { _err "Error copying fullchain file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$FULLCHAINNAME_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$CERTNAME_LABEL" "$DESTINATION_PATH/$CANAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$FULLCHAINNAME_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$CERTNAME_LABEL" "$DESTINATION_PATH/$CANAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi

        elif [ "$CERTTYPE_LABEL" == "cert" ]; then
            # Get KEYNAME and CERTNAME labels
            if ! KEYNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.keyname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.keyname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! CERTNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.certname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.certname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi

            # Copy the _ckey and _ccert files into the container
            docker cp "$_ckey" "$container_id:$DESTINATION_PATH/$KEYNAME_LABEL" || { _err "Error copying key file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_ccert" "$container_id:$DESTINATION_PATH/$CERTNAME_LABEL" || { _err "Error copying cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$CERTNAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$CERTNAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi

        elif [ "$CERTTYPE_LABEL" == "fullchain" ]; then
            # Get KEYNAME and FULLCHAINNAME labels
            if ! KEYNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.keyname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.keyname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! FULLCHAINNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.fullchainname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.fullchainname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi

            # Copy the _ckey and _cfullchain files into the container
            docker cp "$_ckey" "$container_id:$DESTINATION_PATH/$KEYNAME_LABEL" || { _err "Error copying key file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_cfullchain" "$container_id:$DESTINATION_PATH/$FULLCHAINNAME_LABEL" || { _err "Error copying cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$FULLCHAINNAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$FULLCHAINNAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi

        elif [ "$CERTTYPE_LABEL" == "bundledchain" ]; then
            # Get BUNDLENAME labels
            if ! BUNDLENAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.bundlename"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.bundlename for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            
			# Create bundled file from _ckey and _cfullchain
			cat "$_ckey" > "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
			cat "$_cfullchain" >> "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
            # Copy the bundled files into the container
            docker cp "$_bundle" "$container_id:$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error copying VNC cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
			rm "$_bundle"
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
        
        elif [ "$CERTTYPE_LABEL" == "bundledcert" ]; then
            # Get BUNDLENAME labels
            if ! BUNDLENAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.bundlename"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.bundlename for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            
			# Create bundled file from _ckey and _ccert
			cat "$_ckey" > "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
			cat "$_ccert" >> "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
            # Copy the bundled files into the container
            docker cp "$_bundle" "$container_id:$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error copying VNC cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
			rm "$_bundle"
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
        
        elif [ "$CERTTYPE_LABEL" == "bundledca" ]; then
            # Get BUNDLENAME labels
            if ! BUNDLENAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.bundlename"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.bundlename for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            
			# Create bundled file from _ckey and _cca
			cat "$_ckey" > "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
			cat "$_cca" >> "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
            # Copy the bundled files into the container
            docker cp "$_bundle" "$container_id:$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error copying VNC cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
			rm "$_bundle"
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi

        elif [ "$CERTTYPE_LABEL" == "crashplan" ]; then
            # Get KEYNAME, BUNDLENAME and FULLCHAINNAME labels
            if ! KEYNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.keyname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.keyname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! BUNDLENAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.bundlename"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.bundlename for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi
            if ! FULLCHAINNAME_LABEL=$(docker inspect --format='{{index .Config.Labels "sh.acme.autoload.fullchainname"}}' "$container_id"); then
                _err "Error getting sh.acme.autoload.fullchainname for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
            fi

			# Create bundled file from _ckey and _cfullchain
			cat "$_ckey" > "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
			cat "$_cfullchain" >> "$_bundle"
			if [ "$?" != "0" ]; then
				_err "Error generating bundled file for $container_id ($container_name)"
                ERROR_FLAG=true
                continue
			fi
            # Copy the _ckey, _cfullchain files into the container
            docker cp "$_ckey" "$container_id:$DESTINATION_PATH/$KEYNAME_LABEL" || { _err "Error copying key file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            docker cp "$_cfullchain" "$container_id:$DESTINATION_PATH/$FULLCHAINNAME_LABEL" || { _err "Error copying cert file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            # Copy the bundled files into the container
            docker cp "$_bundle" "$container_id:$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error copying bundled file to $container_id ($container_name)"; ERROR_FLAG=true; continue; }
            rm "$_bundle"
            _info "$CERTTYPE_LABEL certificate type files successfully copied to container: $container_id ($container_name)"

            # Apply umask if specified
            if [ -n "$CERTUMASK_LABEL" ]; then
                docker exec -u 0 "$container_id" chmod "$CERTUMASK_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$FULLCHAINNAME_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file permissions to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi
            
            # Apply ownership if specified
            if [ "$CERTSETOWNERSHIP" -eq 1 ]; then
                docker exec -u 0 "$container_id" chown "$CERTOWNER_LABEL:$CERTGROUP_LABEL" "$DESTINATION_PATH/$KEYNAME_LABEL" "$DESTINATION_PATH/$FULLCHAINNAME_LABEL" "$DESTINATION_PATH/$BUNDLENAME_LABEL" || { _err "Error applying file ownership to $container_id ($container_name)"; ERROR_FLAG=true; }
            fi

        else
            # Set error flag and print error message
            ERROR_FLAG=true
            _err "Error, incorrect certificate type defined in sh.acme.autoload.certtype for $container_id ($container_name)"
			continue
        fi
		
		_info "Restarting container: $container_id ($container_name)"
        docker restart "$container_id" || { _err "Error restarting $container_id  ($container_name)"; ERROR_FLAG=true; continue; }
    
	    _info "Container restarted: $container_id ($container_name)"

    done < <(docker ps --filter "label=sh.acme.autoload.domain=$_cdomain" --quiet)

    if [ "$_container_count" -eq 0 ]; then
        _err "Warning: no running container has the label sh.acme.autoload.domain=$_cdomain, nothing deployed"
    fi

    # Remove temporary files containing the private key
    rm -rf "$_bundle_dir"
    rm -f "$_import_pkcs12"

    # Check if any errors occurred during processing
    if [ "$ERROR_FLAG" = true ]; then
        _err "Docker Multi Deploy script completed with errors."
        return 1
    fi
}
