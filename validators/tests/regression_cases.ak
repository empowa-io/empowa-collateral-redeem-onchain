use aiken/collection/list.{all, range}
use aiken/interval.{entirely_after}
use aiken/primitive/bytearray.{concat}
use cardano/address.{Address, VerificationKey, with_delegation_key}
use cardano/assets.{from_asset, from_lovelace, merge}
use cardano/transaction.{
  DatumHash, Input, NoDatum, Output, Transaction, placeholder,
}
use config.{
  burn_nft_name, burn_nft_pid, contract_treasury_asset_quantity,
  contract_treasury_lovelace_quantity, contract_treasury_marker_name,
  n2a_change_rate, owner_key_hash, payout_asset_name, payout_asset_pid,
  start_change_time, unlock_unclaimed_assets_time,
}
use default.{
  contract_address, contract_policy_id, owner_address, user_address,
  utxo_contract_ref, utxo_default_ref,
}
use empowa_swap
use helpers.{aggregate_payouts, filter_burned_only, verify_payouts}
use types.{Bootstrap, Exchange, Recall}

fn receipt_name(suffix: ByteArray) -> ByteArray {
  concat(burn_nft_name, suffix)
}

fn treasury(amount: Int) -> Output {
  Output {
    address: contract_address,
    value: from_lovelace(contract_treasury_lovelace_quantity)
      |> merge(from_asset(payout_asset_pid, payout_asset_name, amount))
      |> merge(from_asset(contract_policy_id, contract_treasury_marker_name, 1)),
    datum: NoDatum,
    reference_script: None,
  }
}

fn receipt_input(a: Int, b: Int) -> Input {
  Input(
    utxo_default_ref,
    Output {
      address: user_address,
      value: from_lovelace(2_000_000)
        |> merge(from_asset(burn_nft_pid, receipt_name("A"), a))
        |> merge(from_asset(burn_nft_pid, receipt_name("B"), b)),
      datum: NoDatum,
      reference_script: None,
    },
  )
}

fn payout(units: Int) -> Output {
  Output {
    address: user_address,
    value: from_lovelace(2_000_000)
      |> merge(
          from_asset(
            payout_asset_pid,
            payout_asset_name,
            n2a_change_rate * units,
          ),
        ),
    datum: NoDatum,
    reference_script: None,
  }
}

fn normal_exchange() -> Transaction {
  Transaction {
    ..placeholder,
    inputs: [
      receipt_input(1, 0),
      Input(utxo_contract_ref, treasury(contract_treasury_asset_quantity)),
    ],
    outputs: [
      payout(1),
      treasury(contract_treasury_asset_quantity - n2a_change_rate),
    ],
    mint: from_asset(burn_nft_pid, receipt_name("A"), -1),
    validity_range: entirely_after(start_change_time),
  }
}

test consumes_partial_quantity_from_one_input() {
  filter_burned_only(
    [Pair(user_address, [Pair(receipt_name("A"), 3)])],
    [Pair(receipt_name("A"), -2)],
  ) == [Pair(user_address, n2a_change_rate * 2)]
}

fn underpaid_exchange() -> Transaction {
  let paid = payout(1)
  let owner = Output {
    address: owner_address,
    // The unburned receipt may go to an unrelated address.
    value: from_lovelace(contract_treasury_lovelace_quantity)
      |> merge(from_asset(burn_nft_pid, receipt_name("A"), 1)),
    datum: NoDatum,
    reference_script: None,
  }
  Transaction {
    ..placeholder,
    inputs: [
      receipt_input(3, 1),
      Input(utxo_contract_ref, treasury(n2a_change_rate)),
    ],
    outputs: [paid, owner],
    mint: from_asset(burn_nft_pid, receipt_name("A"), -2)
      |> merge(from_asset(burn_nft_pid, receipt_name("B"), -1))
      |> merge(
          from_asset(contract_policy_id, contract_treasury_marker_name, -1),
        ),
    validity_range: entirely_after(start_change_time),
  }
}

test rejects_burning_three_receipts_while_paying_for_one() fail {
  let tx = underpaid_exchange()
  and {
    empowa_swap.empowa_swap.spend(None, Exchange, utxo_contract_ref, tx),
    empowa_swap.empowa_swap.mint(Exchange, contract_policy_id, tx),
  }
}

fn reference_script_change_exchange() -> Transaction {
  let tx = normal_exchange()
  expect [paid, change] = tx.outputs
  let change = Output {
    ..change,
    reference_script: Some(
      #"00000000000000000000000000000000000000000000000000000000",
    ),
  }
  Transaction { ..tx, outputs: [paid, change] }
}

test rejects_treasury_change_with_reference_script() fail {
  empowa_swap.empowa_swap.spend(
    None,
    Exchange,
    utxo_contract_ref,
    reference_script_change_exchange(),
  )
}

fn reference_script_recall() -> Transaction {
  let locked = treasury(contract_treasury_asset_quantity)
  let locked = Output {
    ..locked,
    reference_script: Some(
      #"00000000000000000000000000000000000000000000000000000000",
    ),
  }
  let owner = Output {
    ..locked,
    address: owner_address,
    value: from_lovelace(contract_treasury_lovelace_quantity)
      |> merge(
          from_asset(
            payout_asset_pid,
            payout_asset_name,
            contract_treasury_asset_quantity,
          ),
        ),
    reference_script: None,
  }
  Transaction {
    ..placeholder,
    inputs: [Input(utxo_contract_ref, locked)],
    outputs: [owner],
    mint: from_asset(contract_policy_id, contract_treasury_marker_name, -1),
    extra_signatories: [owner_key_hash],
    validity_range: entirely_after(unlock_unclaimed_assets_time),
  }
}

test recalls_treasury_with_reference_script_after_deadline() {
  let tx = reference_script_recall()
  and {
    empowa_swap.empowa_swap.spend(None, Recall, utxo_contract_ref, tx),
    empowa_swap.empowa_swap.mint(Recall, contract_policy_id, tx),
  }
}

test payout_order_is_independent_for_addresses_sharing_payment_key() {
  let a = user_address
  let b = with_delegation_key(
    user_address,
    #"00000000000000000000000000000000000000000000000000000000",
  )
  let expected = aggregate_payouts(
    [Pair(a, n2a_change_rate), Pair(b, n2a_change_rate)],
  )
  let actual = aggregate_payouts(
    [Pair(b, n2a_change_rate), Pair(a, n2a_change_rate)],
  )
  verify_payouts(actual, expected, 0, False)
}

test partial_burn_amount_survives_unrelated_burn_entries() {
  filter_burned_only(
    [
      Pair(
        user_address,
        [Pair(receipt_name("A"), 3), Pair(receipt_name("B"), 1)],
      ),
    ],
    [Pair(receipt_name("A"), -2), Pair(receipt_name("B"), -1)],
  ) == [Pair(user_address, n2a_change_rate * 3)]
}

test rejects_partial_burn_overpayment_with_multiple_asset_names() fail {
  let tx = underpaid_exchange()
  expect [receipt, _] = tx.inputs
  expect [_, owner] = tx.outputs
  // Inputs: 3A + 1B and four payouts from the treasury.
  // Burn: 2A + 1B and the treasury marker. Outputs retain the unburned 1A.
  // Token values balance, but the user receives four payouts for three units.
  let tx = Transaction {
    ..tx,
    inputs: [receipt, Input(utxo_contract_ref, treasury(n2a_change_rate * 4))],
    outputs: [payout(4), owner],
  }
  and {
    empowa_swap.empowa_swap.spend(None, Exchange, utxo_contract_ref, tx),
    empowa_swap.empowa_swap.mint(Exchange, contract_policy_id, tx),
  }
}

test rejects_recall_signed_by_another_key_to_that_keys_address() fail {
  let attacker_key_hash = #"11111111111111111111111111111111111111111111111111111111"
  let tx = reference_script_recall()
  expect [input] = tx.inputs
  expect [destination] = tx.outputs
  let tx = Transaction {
    ..tx,
    inputs: [
      Input {
        ..input,
        output: Output { ..input.output, reference_script: None },
      },
    ],
    outputs: [
      Output {
        ..destination,
        address: Address(VerificationKey(attacker_key_hash), None),
      },
    ],
    extra_signatories: [attacker_key_hash],
  }
  and {
    empowa_swap.empowa_swap.spend(None, Recall, utxo_contract_ref, tx),
    empowa_swap.empowa_swap.mint(Recall, contract_policy_id, tx),
  }
}

fn exchange_with_fee() -> Transaction {
  let tx = normal_exchange()
  expect [receipt, locked] = tx.inputs
  Transaction {
    ..tx,
    fee: 1_000_000,
    inputs: [
      Input {
        ..receipt,
        output: Output {
          ..receipt.output,
          value: receipt.output.value |> merge(from_lovelace(1_000_000)),
        },
      },
      locked,
    ],
  }
}

// The treasury's complete address should be preserved when returning change.
test rejects_changing_treasury_stake_credential() fail {
  let tx = exchange_with_fee()
  expect [paid, change] = tx.outputs
  let changed = Output {
    ..change,
    address: with_delegation_key(
      change.address,
      #"11111111111111111111111111111111111111111111111111111111",
    ),
  }
  empowa_swap.empowa_swap.spend(
    None,
    Exchange,
    utxo_contract_ref,
    Transaction { ..tx, outputs: [paid, changed] },
  )
}

// Bootstrap accepts an extra token, which should remain protected in Exchange.
test rejects_moving_extra_treasury_asset_to_exchange_recipient() fail {
  let extra_asset = from_asset(
    #"22222222222222222222222222222222222222222222222222222222",
    "EXTRA",
    1,
  )
  let locked = treasury(contract_treasury_asset_quantity)
  let locked = Output { ..locked, value: locked.value |> merge(extra_asset) }
  let initial_funds = Output {
    ..locked,
    address: owner_address,
    value: from_lovelace(contract_treasury_lovelace_quantity + 1_000_000)
      |> merge(
          from_asset(
            payout_asset_pid,
            payout_asset_name,
            contract_treasury_asset_quantity,
          ),
        )
      |> merge(extra_asset),
  }
  let bootstrap_tx = Transaction {
    ..placeholder,
    fee: 1_000_000,
    inputs: [Input(utxo_default_ref, initial_funds)],
    outputs: [locked],
    mint: from_asset(contract_policy_id, contract_treasury_marker_name, 1),
  }
  // Ensure the fixture can be created through the contract's Bootstrap branch.
  expect
    empowa_swap.empowa_swap.mint(Bootstrap, contract_policy_id, bootstrap_tx)

  let tx = exchange_with_fee()
  expect [receipt, _] = tx.inputs
  expect [paid, change] = tx.outputs
  let tx = Transaction {
    ..tx,
    inputs: [receipt, Input(utxo_contract_ref, locked)],
    outputs: [
      Output { ..paid, value: paid.value |> merge(extra_asset) },
      change,
    ],
  }
  empowa_swap.empowa_swap.spend(None, Exchange, utxo_contract_ref, tx)
}

test accepts_correct_partial_burn_with_multiple_asset_names() {
  let tx = underpaid_exchange()
  expect [receipt, _] = tx.inputs
  expect [_, owner] = tx.outputs
  let tx = Transaction {
    ..tx,
    inputs: [receipt, Input(utxo_contract_ref, treasury(n2a_change_rate * 3))],
    outputs: [payout(3), owner],
  }
  and {
    empowa_swap.empowa_swap.spend(None, Exchange, utxo_contract_ref, tx),
    empowa_swap.empowa_swap.mint(Exchange, contract_policy_id, tx),
  }
}

test partial_burn_allocation_across_addresses_and_burn_entry_orders() {
  range(0, 999)
    |> all(
        fn(example) {
          let a1 = example % 10 + 1
          let b1 = example / 10 % 10 + 1
          let a2 = example / 100 + 1
          let b2 = 11 - a1
          let burned_a = example / 3 % ( a1 + a2 + 1 )
          let burned_b = example / 7 % ( b1 + b2 + 1 )
          let first_a = if burned_a < a1 {
            burned_a
          } else {
            a1
          }
          let first_b = if burned_b < b1 {
            burned_b
          } else {
            b1
          }
          let expected = [
            Pair(
              owner_address,
              ( burned_a + burned_b - first_a - first_b ) * n2a_change_rate,
            ),
            Pair(user_address, ( first_a + first_b ) * n2a_change_rate),
          ]
          let candidates = [
            Pair(
              user_address,
              [
                Pair(receipt_name("A"), a1),
                Pair(receipt_name("B"), b1),
                Pair(receipt_name("C"), 4),
              ],
            ),
            Pair(
              owner_address,
              [Pair(receipt_name("B"), b2), Pair(receipt_name("A"), a2)],
            ),
          ]
          let burning_ab = [
            Pair(receipt_name("A"), -burned_a),
            Pair(receipt_name("B"), -burned_b),
          ]
          let burning_ba = [
            Pair(receipt_name("B"), -burned_b),
            Pair(receipt_name("A"), -burned_a),
          ]
          and {
            filter_burned_only(candidates, burning_ab) == expected,
            filter_burned_only(candidates, burning_ba) == expected,
          }
        },
      )
}

test accepts_exchange_for_user_with_delegation_key() {
  let tx = exchange_with_fee()
  expect [receipt, locked] = tx.inputs
  expect [paid, change] = tx.outputs
  let delegated_user_address = with_delegation_key(
    user_address,
    #"33333333333333333333333333333333333333333333333333333333",
  )
  let tx = Transaction {
    ..tx,
    inputs: [
      Input {
        ..receipt,
        output: Output { ..receipt.output, address: delegated_user_address },
      },
      locked,
    ],
    outputs: [Output { ..paid, address: delegated_user_address }, change],
  }
  empowa_swap.empowa_swap.spend(None, Exchange, utxo_contract_ref, tx)
}

test accepts_recall_to_owner_with_delegation_key() {
  let tx = reference_script_recall()
  expect [owner] = tx.outputs
  let tx = Transaction {
    ..tx,
    outputs: [
      Output {
        ..owner,
        address: with_delegation_key(
          owner_address,
          #"33333333333333333333333333333333333333333333333333333333",
        ),
      },
    ],
  }
  and {
    empowa_swap.empowa_swap.spend(None, Recall, utxo_contract_ref, tx),
    empowa_swap.empowa_swap.mint(Recall, contract_policy_id, tx),
  }
}

test rejects_treasury_change_with_unavailable_datum_hash() fail {
  let tx = exchange_with_fee()
  expect [paid, change] = tx.outputs
  // No datum preimage is provided. Future spending of this output would require it.
  let change = Output {
    ..change,
    datum: DatumHash(
      #"4444444444444444444444444444444444444444444444444444444444444444",
    ),
  }
  empowa_swap.empowa_swap.spend(
    None,
    Exchange,
    utxo_contract_ref,
    Transaction { ..tx, outputs: [paid, change] },
  )
}
