#!/bin/bash

#run as ". SCRIPT"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null)"

export ARTIFACTS_PATH="$(dirname "$SCRIPT_DIR")/artifacts"
export TX_FILES="$SCRIPT_DIR"

export CONTRACT_1_2_REF_UTXO="4e9b6be86b183c3bd8b12a90ae77169182447a861cf0e274e335921bff6d561e#0"
export CONTRACT_1_3_REF_UTXO="5a1e6e3f355e97249f1ae636f2a845f6296e5b599536875786ac73a7015e6cea#0"
export CONTRACT_1_4_REF_UTXO="00a08ba1d2c3699b1c19a2a63af609a4cfdd78aebfa7ee0e615933e60b2ee5c7#0"

export TREASURY_ASSET_NAME=$(echo -n "TRS" | xxd -ps | tr -d '\n')

export EXCH_TIME=1
export RECALL_TIME=1

export NFT_1_2_VKEY="$TX_FILES/keys/nft_1_policy.vkey"
export NFT_1_2_SKEY="$TX_FILES/keys/nft_1_policy.skey"
export NFT_1_2_SCRIPT="$TX_FILES/keys/nft_1_policy.script"
export NFT_1_2_PID=$(cat "$TX_FILES/keys/nft_1_policy.id")
export NFT_1_2_CORRECT_NAME=$(echo -n "Empowa Collateral v1.2 - test" | xxd -ps | tr -d '\n')

export NFT_1_3_VKEY="$TX_FILES/keys/nft_2_policy.vkey"
export NFT_1_3_SKEY="$TX_FILES/keys/nft_2_policy.skey"
export NFT_1_3_SCRIPT="$TX_FILES/keys/nft_2_policy.script"
export NFT_1_3_PID=$(cat "$TX_FILES/keys/nft_2_policy.id")
export NFT_1_3_CORRECT_NAME=$(echo -n "Empowa Collateral v1.3 - test" | xxd -ps | tr -d '\n')

export NFT_1_4_VKEY="$TX_FILES/keys/nft_2_policy.vkey"
export NFT_1_4_SKEY="$TX_FILES/keys/nft_2_policy.skey"
export NFT_1_4_SCRIPT="$TX_FILES/keys/nft_2_policy.script"
export NFT_1_4_PID=$(cat "$TX_FILES/keys/nft_2_policy.id")
export NFT_1_4_CORRECT_NAME=$(echo -n "Empowa Collateral v1.4 - test" | xxd -ps | tr -d '\n')

export POA_VKEY="$TX_FILES/keys/poa_policy.vkey"
export POA_SKEY="$TX_FILES/keys/poa_policy.skey"
export POA_SCRIPT="$TX_FILES/keys/poa_policy.script"
export POA_PID="$(cat "$TX_FILES/keys/poa_policy.id")"
export POA_ASSET_NAME=$(echo -n "EMP" | xxd -ps | tr -d '\n')

export USER_VKEY="$TX_FILES/keys/user.vkey"
export USER_SKEY="$TX_FILES/keys/user.skey"
export USER_ADDR=$(cat "$TX_FILES/keys/user.addr")
export USER_EXT_ADDR="addr_test1qrd8nf6j06zkuhsmzefudj8py40hnk878zm7p2tmkhggwtzdp276p7j8023vmum9wu8gp7q54f3rjke45j0klk3pmwvsejezh4"

export OWNER_VKEY="$TX_FILES/keys/owner.vkey"
export OWNER_SKEY="$TX_FILES/keys/owner.skey"
export OWNER_ADDR=$(cat "$TX_FILES/keys/owner.addr")
export OWNER_KEYHASH=$(cat "$TX_FILES/keys/owner.vkh")

export BOOTSTRAP_RDM="$TX_FILES/redeemers/bootstrap.json"
export EXCHANGE_RDM="$TX_FILES/redeemers/exchange.json"
export RECALL_RDM="$TX_FILES/redeemers/recall.json"

export CONTRACT_1_2_SCRIPT="$ARTIFACTS_PATH/empowa_v1.2/contract.script"
export CONTRACT_1_2_ADDR=$(cat "$ARTIFACTS_PATH/empowa_v1.2/contract.addr")
export CONTRACT_1_2_PID=$(cat "$ARTIFACTS_PATH/empowa_v1.2/contract.pid")

export CONTRACT_1_3_SCRIPT="$ARTIFACTS_PATH/empowa_v1.3/contract.script"
export CONTRACT_1_3_ADDR=$(cat "$ARTIFACTS_PATH/empowa_v1.3/contract.addr")
export CONTRACT_1_3_PID=$(cat "$ARTIFACTS_PATH/empowa_v1.3/contract.pid")

export CONTRACT_1_4_SCRIPT="$ARTIFACTS_PATH/empowa_v1.4/contract.script"
export CONTRACT_1_4_ADDR=$(cat "$ARTIFACTS_PATH/empowa_v1.4/contract.addr")
export CONTRACT_1_4_PID=$(cat "$ARTIFACTS_PATH/empowa_v1.4/contract.pid")

generate_nft() {
    local text=$1
    local from=$2
    local to=$3
    local pid="NFT_${text}_PID"
    local name="NFT_${text}_CORRECT_NAME"
    local i

    for ((i=from; i<=to; i++)); do
        (( i > from )) && printf ' + '
        printf '1 %s.%s%02d' "${!pid}" "${!name}" "$i"
    done
}

export -f generate_nft


#usage
#  --tx-out "$ADDRESS + 2000000 + $(generate_nft 1_2 1 10)" \
#  --mint "$(generate_nft 1_2 1 10) + $(generate_nft 1_3 11 20)" \
#
#Don't forget to run ". init.sh" before