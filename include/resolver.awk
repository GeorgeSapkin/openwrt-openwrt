#!/usr/bin/awk -f
# Resolve underspecified image builder package specs into concrete apk package
# names.
#
# Usage (from the image builder Makefile):
#   $(APK) query \
#       --fields name,provider-priority,provides,tags \
#       --match tags 'openwrt:abiversion=*' | \
#   awk \
#       -f $(PATH_TO_SCRIPT)/resolver.awk \
#       -v packages="$(BUILD_PACKAGES)" \
#       -v RS=
#
# Input:
#   packages - space separated package specs, "name" or "name=version".
#   stdin    - apk query output in paragraph mode (RS=), one package per
#              paragraph, fields in query order:
#
#              Name: <name><abi>
#              Provider-Priority: <n>               optional
#              Provides: <alias>[abi][=<ver>] ...   optional
#              Tags: openwrt:abiversion=<abi>       always present via --match
#
#   A token ending in ":" is a field label; apk package names never contain ":"
#   so provides entries cannot be mistaken for labels. Labels are matched case-
#   insensitively.
#
# Output:
#   One line of space separated specs. Resolution rules:
#
#   - Unpinned requests (<name>) pass through unchanged. apk's solver matches
#     bare provides and applies provider-priority itself.
#   - A pinned request (<name>=<version>) matching a real package name is
#     emitted as <name>[<abi>]=<version> (the ABI suffix comes from the
#     package's own tag). Multiple matches with different ABIs result in an
#     error.
#   - A pinned request matching only a provides alias is emitted as
#     <alias>[<abi>]=<version>, using the ABI suffix of the provider with the
#     highest provider-priority (mirroring apk's solver choice). Multiple
#     matches with different ABIs result in an error.
#   - A pinned request that cannot be resolved passes through as
#     <name>=<version> so apk fails with a clear error.
#
# Copyright (C) 2026 OpenWrt.org
#
# SPDX-License-Identifier: GPL-2.0-only

# Remove a trailing ABI suffix from a name if present.
function strip_abi(name, abi) {
    if ( \
        abi != "" && length(name) > length(abi) && \
        substr(name, length(name) - length(abi) + 1) == abi \
    ) {
        return substr(name, 1, length(name) - length(abi))
    }

    return name
}

function process_provider(idx, providers, nprovider, priorities, name, full, abi, priority) {
    if (name in idx && abi in idx[name]) {
        if (priority > priorities[name][abi]) {
            priorities[name][abi] = priority
        }
    } else {
        if (!(name in nprovider)) nprovider[name] = 0
        else nprovider[name] += 1

        idx[name][abi] = nprovider[name]
        priorities[name][abi] = priority
        providers[name][nprovider[name]] = full
    }
}

function print_provider(providers, nprovider, name, versions) {
    if (name in providers && nprovider[name] == 0) {
        printf "%s=%s ", providers[name][0], versions[name]
        return 1
    } else if (name in providers && nprovider[name] > 0) {
        print "ERROR: unable to select packages:" > "/dev/stderr"
        printf "  %s (ambiguous packages):\n", name > "/dev/stderr"
        for (idx = 0; idx <= nprovider[name]; idx++) {
            printf "    candidate: %s=%s\n", providers[name][idx], versions[name] > "/dev/stderr"
        }
        exit 1
    }
}

# Parse the requested specs. versions[name] = requested version, "" when
# unpinned. npinned counts packages with an explicit version and doubles as the
# main rule pattern so record parsing is skipped entirely when none are pinned.
BEGIN {
    nitems = split(packages, items, " ")

    for (idx = 1; idx <= nitems; idx++) {
        split(items[idx], pair, "=")
        if (pair[1] == "") continue
        versions[pair[1]] = pair[2]
        if (pair[2] != "") npinned++
    }
}

# Parse one paragraph per ABI-tagged package. Only run when at least one package
# is pinned.
npinned {
    name_full = $2
    priority = 0
    abi = ""

    # ABI tag: scan the tags section backwards from end of record. The section
    # is last, but the tag's position among other tags is not guaranteed, so do
    # not assume $NF.
    for (idx = NF; idx >= 3; idx--) {
        if (tolower($idx) == "tags:") break

        if ($idx ~ /^openwrt:abiversion=/) {
            split($idx, parts, "=")
            abi = parts[2]
        }
    }

    # Provides: everything after "Name:" up to the "Tags:" label. The
    # "provides:" line may be absent, in which case exit immediately. Build the
    # alias -> concrete name map:
    #   providers[base alias]       = base alias + abi  (suffixed form)
    #   providers[already suffixed] = itself            (no double suffix)
    #
    # Keep the highest provider-priority per alias so the emitted name matches
    # the provider apk's solver would select.
    for (idx = 3; idx <= NF; idx++) {
        if (tolower($idx) == "tags:") break

        if ($idx ~ /:$/) {
            if (tolower($idx) == "provider-priority:") {
                priority = $(idx + 1) + 0
            }
            continue
        }

        provider_name_full = $idx
        sub(/=.*/, "", provider_name_full)
        provider_name = strip_abi(provider_name_full, abi)

        process_provider( \
            provider_idx, \
            providers, \
            nprovider, \
            priorities, \
            provider_name, \
            provider_name abi, \
            abi, \
            priority \
        )
        if (provider_name != provider_name_full) {
            process_provider( \
                provider_idx, \
                providers, \
                nprovider, \
                priorities, \
                provider_name_full, \
                provider_name_full, \
                abi, \
                priority \
            )
        }
    }

    # Found path: a pinned request that names a real package directly.
    name = strip_abi(name_full, abi)
    process_provider( \
        base_idx, \
        base_providers, \
        nbase, \
        base_priorities, \
        name, \
        name abi, \
        abi, \
        priority \
    )
}

# Print results:
#   unpinned                     -> pass through, apk resolves bare provides
#   pinned, found one package    -> <name><abi>=<version>
#   pinned, found multiple package ABIs -> show error
#   pinned, found one provider   -> highest-priority <provider><abi>=<version>
#   pinned, found multiple provider ABIs -> show error
#   pinned, unknown              -> pass through, apk shows an error
END {
    for (name in versions) {
        if (versions[name] == "") {
            printf "%s ", name
            continue
        }

        if (print_provider(base_providers, nbase, name, versions) == 1) continue

        if (print_provider(providers, nprovider, name, versions) == 1) continue

        printf "%s=%s ", name, versions[name]
    }

    printf "\n"
}
