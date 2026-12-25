#!/bin/bash
# Keep development builds tied to this Mac's project-specific certificate.
# No system trust settings, keychain entries or privacy grants are modified.
source "$(dirname "$0")/env.sh"
bundle=${1:?Pass the app bundle}
dir="$HOME/Library/Developer/Athren Recall/LocalSigning"
if [[ -n "${RECALL_SIGNING_IDENTITY:-}" || ( ! -e "$dir" && "${RECALL_LOCAL_SIGNING:-}" != 1 ) ]]; then
    if [[ -f "$bundle/Contents/Helpers/RecallRank" ]]; then
        codesign --force --options runtime --identifier nl.athren.recall.rank --sign "${RECALL_SIGNING_IDENTITY:--}" "$bundle/Contents/Helpers/RecallRank"
    fi
    codesign --force --options runtime --entitlements App/Recall.entitlements --sign "${RECALL_SIGNING_IDENTITY:--}" "$bundle"
    exit
fi
signer="$PWD/.work/localsigner/bin/rcodesign"
if [[ ! -x "$signer" ]]; then
    CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_OPT_LEVEL=1 CARGO_PROFILE_RELEASE_DEBUG=0 \
        cargo install --locked apple-codesign --version 0.29.0 --root "$PWD/.work/localsigner" --jobs 3
fi
scratch=$(mktemp -d .work/sign.XXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
if [[ ! -e "$dir" ]]; then
    mkdir -p "$(dirname "$dir")"
    mkdir -m 700 "$dir"
    cat > "$scratch/openssl.cnf" <<'CONF'
[req]
prompt = no
distinguished_name = subject
x509_extensions = usage
[subject]
CN = Athren Recall Local Development
[usage]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
    openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -config "$scratch/openssl.cnf" \
        -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>"$scratch/log" || { echo "Could not create the local signing key." >&2; exit 1; }
fi
# Never silently replace a lost key or fall back to a build-specific signature.
for item in "$dir" "$dir/key.pem" "$dir/cert.pem"; do
    if [[ -L "$item" || ! -O "$item" || $(stat -f %Lp "$item") != [67]00 ]]; then
        echo "Check local signing identity ownership and private permissions in $dir." >&2
        exit 1
    fi
done
openssl x509 -in "$dir/cert.pem" -noout -checkend 0 >/dev/null
leaf=$(openssl x509 -in "$dir/cert.pem" -outform DER | shasum | cut -c1-40)
requirement="identifier \"nl.athren.recall\" and certificate leaf = H\"$leaf\""
csreq -r "=$requirement" -b "$scratch/requirement"
"$signer" sign --pem-file "$dir/key.pem" --pem-file "$dir/cert.pem" --code-requirements-file "$scratch/requirement" \
    --binary-identifier Contents/Helpers/RecallRank:nl.athren.recall.rank --code-signature-flags Contents/Helpers/RecallRank:runtime \
    --entitlements-xml-file App/Recall.entitlements --code-signature-flags runtime --timestamp-url none "$bundle"
codesign --verify --strict --deep -R="$requirement" "$bundle"
codesign -d -r- "$bundle" 2>&1 | grep -Fx "designated => $requirement"
