# shellcheck shell=bash
export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent.socket"

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/apos/github-ssh"
keys=(github_signing_key github_auth_key)

add_key() {
    local key="$1" credential="$2"
    # A wrong saved passphrase should fail once instead of starting a prompt loop.
    APOS_GITHUB_CREDENTIAL_NAME="$key" APOS_GITHUB_CREDENTIAL="$credential" \
        LC_ALL=C SSH_ASKPASS="$APOS_GITHUB_ASKPASS" SSH_ASKPASS_REQUIRE=force \
        ssh-add -q -t 12h "$HOME/.ssh/$key" </dev/null
}

enroll_key() (
    key="$1"
    credential="$state_dir/$key.cred"
    if [[ -r "$credential" ]] && add_key "$key" "$credential" 2>/dev/null; then
        return 0
    fi

    umask 077
    install -d -m 0700 "$state_dir" || return 1
    candidate="$(mktemp "$state_dir/.credential.XXXXXX")" || return 1
    trap 'unlink "$candidate" 2>/dev/null || true' EXIT
    message="Save the passphrase for $key on this computer"
    if [[ -t 0 ]]; then
        prompt=(systemd-ask-password --timeout=0 "$message")
    else
        prompt=("$APOS_GITHUB_GUI_PROMPT" "$message")
    fi
    # Only the encrypted credential goes on disk. The prompt's output goes
    # directly into systemd-creds and never becomes a shell argument.
    if ! "${prompt[@]}" | systemd-creds --user --with-key=host --name="$key" encrypt - "$candidate"; then
        echo "Enrollment cancelled for $key." >&2
        return 1
    fi
    if ! add_key "$key" "$candidate"; then
        echo "Could not unlock $key with that passphrase; the credential was not saved." >&2
        return 1
    fi
    mv -fT "$candidate" "$credential" || return 1
    echo "Enrolled $key."
)

case "${1:-unlock}" in
unlock | enroll) mode="${1:-unlock}" ;;
*)
    echo 'Usage: apos-github-keys [unlock|enroll]' >&2
    exit 2
    ;;
esac

result=0
for key in "${keys[@]}"; do
    [[ -r "$HOME/.ssh/$key" ]] || continue
    credential="$state_dir/$key.cred"
    if [[ "$mode" == enroll ]]; then
        enroll_key "$key" || result=1
    elif [[ ! -r "$credential" ]]; then
        SSH_ASKPASS_REQUIRE=never ssh-add -q -t 12h "$HOME/.ssh/$key" </dev/null 2>/dev/null || true
    else
        if ! add_key "$key" "$credential"; then
            echo "Could not load $key; run apos-github-keys enroll to refresh its credential." >&2
            result=1
        fi
    fi
done
exit "$result"
