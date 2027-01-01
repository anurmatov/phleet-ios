#!/usr/bin/env bash
#
# Asserts that every input the signed release needs is present before anything is created.
#
# release.yml calls this as its first step, so a release with a missing secret stops here
# rather than part-way through building a keychain. It lives in a script, not inline in the
# workflow, so that ci.yml can prove on an ordinary pull request that it actually fails --
# workflow_dispatch never runs on a PR, so an inline check could never be exercised.
#
# The check path uses shell builtins only. The self-test runs this script under `env -i`, which
# leaves it with no PATH, and an external command would fail for the wrong reason.
#
# Usage:
#   check-release-inputs.sh              print missing input names, exit 1 if any
#   check-release-inputs.sh --self-test  prove it fails with an empty environment

set -uo pipefail

# The ten inputs of the pinned release signing model. Values are supplied at run time as
# GitHub secrets and repository variables; none of them is in this repository.
#
# Three provisioning profiles, one for each thing that is signed: the app, its widget and its
# share sheet. An extension is signed with a profile of its own, so a release with only the
# app's would stop at the archive, after a keychain had already been built.
REQUIRED_INPUTS="
APP_STORE_CONNECT_KEY_ID
APP_STORE_CONNECT_ISSUER_ID
APP_STORE_CONNECT_PRIVATE_KEY
DISTRIBUTION_CERTIFICATE_P12
DISTRIBUTION_CERTIFICATE_PASSWORD
PROVISIONING_PROFILE
PROVISIONING_PROFILE_WIDGETS
PROVISIONING_PROFILE_SHARE
KEYCHAIN_PASSWORD
DEVELOPMENT_TEAM
"

check_inputs() {
    local name value missing=0

    for name in $REQUIRED_INPUTS; do
        value="${!name:-}"
        # Whitespace-only counts as missing: an empty secret is a common way for this to go
        # wrong quietly, and it is not a usable value. The case pattern stops at the first
        # non-whitespace byte, so tabs, newlines and runs of any length are covered without the
        # quadratic rewrite that stalled Bash 3.2 on multi-kilobyte profiles.
        case "$value" in
            *[![:space:]]*) ;;
            *)
                printf '%s\n' "$name"
                missing=$((missing + 1))
                ;;
        esac
    done

    if [ "$missing" -ne 0 ]; then
        printf 'error: %d release input(s) missing; see docs/signing-and-release.md\n' \
            "$missing" >&2
        return 1
    fi
    return 0
}

self_test() {
    local script out status failures=0 expected_count=10 reported sorted_expected sorted_actual
    local APP_STORE_CONNECT_KEY_ID APP_STORE_CONNECT_ISSUER_ID APP_STORE_CONNECT_PRIVATE_KEY
    local DISTRIBUTION_CERTIFICATE_P12 DISTRIBUTION_CERTIFICATE_PASSWORD PROVISIONING_PROFILE
    local PROVISIONING_PROFILE_WIDGETS PROVISIONING_PROFILE_SHARE KEYCHAIN_PASSWORD DEVELOPMENT_TEAM
    local big="" i ws matched start_seconds elapsed

    script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

    out="$(env -i "${BASH:-/bin/bash}" "$script" 2>/dev/null)"
    status=$?

    if [ "$status" -eq 1 ]; then
        printf 'ok    exits 1 with an empty environment\n'
    else
        printf 'NOT OK expected exit 1 with an empty environment, got %d\n' "$status" >&2
        failures=$((failures + 1))
    fi

    reported="$(printf '%s\n' "$out" | grep -c '[^[:space:]]' || true)"
    if [ "$reported" -eq "$expected_count" ]; then
        printf 'ok    names exactly %d missing inputs\n' "$expected_count"
    else
        printf 'NOT OK expected %d missing input names, got %d\n' \
            "$expected_count" "$reported" >&2
        failures=$((failures + 1))
    fi

    sorted_expected="$(printf '%s\n' $REQUIRED_INPUTS | sort)"
    sorted_actual="$(printf '%s\n' "$out" | grep '[^[:space:]]' | sort || true)"
    if [ "$sorted_expected" = "$sorted_actual" ]; then
        printf 'ok    names exactly the inputs of the release signing model\n'
    else
        printf 'NOT OK missing-input list does not match the release signing model\n' >&2
        printf 'expected:\n%s\nactual:\n%s\n' "$sorted_expected" "$sorted_actual" >&2
        failures=$((failures + 1))
    fi

    for ((i = 0; i < 6250; i++)); do
        big+="QUJD"
    done

    APP_STORE_CONNECT_KEY_ID="key-id"
    APP_STORE_CONNECT_ISSUER_ID="issuer-id"
    APP_STORE_CONNECT_PRIVATE_KEY="private-key"
    DISTRIBUTION_CERTIFICATE_P12="$big"
    DISTRIBUTION_CERTIFICATE_PASSWORD="certificate-password"
    PROVISIONING_PROFILE="profile"
    PROVISIONING_PROFILE_WIDGETS="profile-widgets"
    PROVISIONING_PROFILE_SHARE="profile-share"
    KEYCHAIN_PASSWORD="keychain-password"
    DEVELOPMENT_TEAM="team-id"

    start_seconds=$SECONDS
    out="$(check_inputs 2>&1)"
    status=$?
    elapsed=$((SECONDS - start_seconds))
    if [ "$status" -eq 0 ] && [ -z "$out" ] && [ "$elapsed" -le 2 ]; then
        printf 'ok    valid inputs, including a ~25 KB value, succeed quickly\n'
    else
        printf 'NOT OK expected valid inputs to succeed quickly, got exit %d in %ds with output: %s\n' \
            "$status" "$elapsed" "${out:-<empty>}" >&2
        failures=$((failures + 1))
    fi

    for ws in "   " $'\t\t' $'\n\n'; do
        APP_STORE_CONNECT_KEY_ID="$ws"
        out="$(check_inputs 2>&1)"
        status=$?
        case "$out" in
            *APP_STORE_CONNECT_KEY_ID*) matched=1 ;;
            *) matched=0 ;;
        esac
        if [ "$status" -eq 1 ] && [ "$matched" -eq 1 ]; then
            printf 'ok    whitespace-only value is rejected as missing\n'
        else
            printf 'NOT OK expected whitespace-only value to be rejected as missing, got exit %d with output: %s\n' \
                "$status" "${out:-<empty>}" >&2
            failures=$((failures + 1))
        fi
    done

    if [ "$failures" -ne 0 ]; then
        printf 'check-release-inputs.sh --self-test: %d assertion(s) failed\n' "$failures" >&2
        exit 1
    fi
    printf 'check-release-inputs.sh --self-test: all assertions passed\n'
}

case "${1:-}" in
    --self-test)
        self_test
        ;;
    "")
        check_inputs
        ;;
    *)
        printf 'usage: %s [--self-test]\n' "${BASH_SOURCE[0]}" >&2
        exit 2
        ;;
esac
