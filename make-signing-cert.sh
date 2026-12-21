#!/bin/zsh
# Creates the "VVin Local Signing" certificate in the login keychain, so every build keeps one signing identity
# and macOS keeps its Accessibility and Microphone permission. It exists only on this Mac and signs only VVin.
# Remove it with: security delete-identity -c "VVin Local Signing"
set -e
name="VVin Local Signing"
if security find-identity -p codesigning | grep -q "\"$name\""; then
    echo "\"$name\" already exists"
    exit 0
fi
dir=$(mktemp -d)
trap 'rm -rf $dir' EXIT
cat > $dir/cert.cnf <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout $dir/key.pem -out $dir/cert.pem -days 3650 -config $dir/cert.cnf 2>/dev/null
# The keychain only reads the older PKCS#12 encryption.
openssl pkcs12 -export -inkey $dir/key.pem -in $dir/cert.pem -out $dir/cert.p12 -passout pass:vvin -name "$name" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
security import $dir/cert.p12 -k ~/Library/Keychains/login.keychain-db -P vvin -T /usr/bin/codesign
echo "Created \"$name\""
