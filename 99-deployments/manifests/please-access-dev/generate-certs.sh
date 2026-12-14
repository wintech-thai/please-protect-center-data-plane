#!/bin/sh
# Generates the please-access.com Radius cert chain for this PoC:
#
#   Root CA (please-access.com)
#     +-- NAS CA        -- signs Radius CLIENT certs (Mikrotik/NAS, test client)
#     +-- Radius CA     -- signs the FreeRadius SERVER cert
#
# Run manually, from this directory: ./generate-certs.sh
#
# Output goes to ./certs/ :
#   - root-ca.pem, nas-ca.pem, radius-ca.pem, server.pem, client.pem  -> public,
#     safe to commit to git (see configmap.yaml).
#   - *.key                                                          -> PRIVATE,
#     do NOT commit. Create the k8s secret manually (see printed
#     kubectl command at the end) and then delete the local .key files
#     or keep them somewhere outside git.
set -eu
cd "$(dirname "$0")/certs"

DAYS_ROOT=3650
DAYS_INTERMEDIATE=3650
DAYS_LEAF=825

gen_ca() {
	name=$1; cn=$2
	openssl genrsa -out "${name}.key" 2048
	openssl req -new -key "${name}.key" -out "${name}.csr" -subj "/CN=${cn}"
}

echo "== Root CA =="
openssl genrsa -out root-ca.key 4096
openssl req -x509 -new -nodes -key root-ca.key -sha256 -days ${DAYS_ROOT} \
	-out root-ca.pem -subj "/CN=please-access.com Root CA" \
	-addext "basicConstraints=critical,CA:true" \
	-addext "keyUsage=critical,keyCertSign,cRLSign"

printf "basicConstraints=critical,CA:true,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\n" > ca-ext.cnf
printf "basicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n" > server-ext.cnf
printf "basicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=clientAuth\n" > client-ext.cnf

echo "== Radius CA (signs the FreeRadius server cert) =="
gen_ca radius-ca "please-access.com Radius CA"
openssl x509 -req -in radius-ca.csr -CA root-ca.pem -CAkey root-ca.key -CAcreateserial \
	-out radius-ca.pem -days ${DAYS_INTERMEDIATE} -sha256 -extfile ca-ext.cnf

echo "== NAS CA (signs Mikrotik/NAS client certs) =="
gen_ca nas-ca "please-access.com NAS CA"
openssl x509 -req -in nas-ca.csr -CA root-ca.pem -CAkey root-ca.key -CAcreateserial \
	-out nas-ca.pem -days ${DAYS_INTERMEDIATE} -sha256 -extfile ca-ext.cnf

echo "== FreeRadius server cert (signed by Radius CA) =="
openssl genrsa -out server.key 2048
openssl req -new -key server.key -out server.csr -subj "/CN=radius-dev.please-access.com"
openssl x509 -req -in server.csr -CA radius-ca.pem -CAkey radius-ca.key -CAcreateserial \
	-out server.pem -days ${DAYS_LEAF} -sha256 -extfile server-ext.cnf

echo "== Test Radius client cert (signed by NAS CA, stands in for a Mikrotik) =="
openssl genrsa -out client.key 2048
openssl req -new -key client.key -out client.csr -subj "/CN=radius-test-client-01"
openssl x509 -req -in client.csr -CA nas-ca.pem -CAkey nas-ca.key -CAcreateserial \
	-out client.pem -days ${DAYS_LEAF} -sha256 -extfile client-ext.cnf

rm -f ./*.csr ./*.srl ./*-ext.cnf

echo ""
echo "Done. Public certs in ./certs/*.pem are safe to commit (see configmap.yaml)."
echo "Private keys (*.key) are NOT committed. Create the k8s secret like this,"
echo "then run on wtt-03 (adjust context/namespace as needed):"
echo ""
echo "  kubectl create namespace please-protect-radius-dev --dry-run=client -o yaml | kubectl apply -f -"
echo "  kubectl create secret generic please-access-radius-tls \\"
echo "    -n please-protect-radius-dev \\"
echo "    --from-file=server.key=$(pwd)/server.key"
echo ""
echo "(client.key / client.pem are only for your local test Radius client, not for the cluster.)"
