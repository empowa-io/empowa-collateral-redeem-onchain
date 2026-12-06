use aiken/collection/list.{map, range, sort}
use aiken/interval.{entirely_after, entirely_before}
use aiken/primitive/bytearray.{concat}
use aiken/primitive/string
use cardano/address.{Address, VerificationKey}
use cardano/assets.{
  Value, ada_asset_name, ada_policy_id, from_asset, from_asset_list,
  from_lovelace, merge, zero,
}
use cardano/transaction.{Input, NoDatum, Output, Transaction, placeholder}
use config.{
  burn_nft_name, burn_nft_pid, contract_treasury_asset_quantity,
  contract_treasury_lovelace_quantity, contract_treasury_marker_name,
  n2a_change_rate, payout_asset_name, payout_asset_pid, start_change_time,
}
use default.{
  contract_address, contract_policy_id, owner_address, utxo_contract_ref,
  utxo_default_ref,
}
use empowa_swap
use types.{Exchange}

fn get_user_addr(pfx) {
  Address(VerificationKey(concat(pfx, "Some user")), None)
}

fn generate_nft_list(
  from: Int,
  to: Int,
  name: ByteArray,
  count: Int,
) -> Pairs<ByteArray, Int> {
  range(from, to)
    |> map(
        fn(number) {
          Pair(
            concat(name, string.to_bytearray(string.from_int(number))),
            count,
          )
        },
      )
    |> sort(
        fn(Pair(name1, _), Pair(name2, _)) { bytearray.compare(name1, name2) },
      )
}

fn get_user_input_with_valid_nfts(
  from: Int,
  to: Int,
  addr_pfx: ByteArray,
  additional_value: Option<Value>,
) -> Input {
  let value =
    when additional_value is {
      Some(additional_value) -> additional_value
      None -> zero
    }
      |> merge(
          from_asset_list(
            [Pair(burn_nft_pid, generate_nft_list(from, to, burn_nft_name, 1))],
          ),
        )

  Input(
    utxo_default_ref,
    Output {
      address: get_user_addr(addr_pfx),
      value,
      datum: NoDatum,
      reference_script: None,
    },
  )
}

fn get_contract_input() -> Input {
  Input(
    utxo_contract_ref,
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            payout_asset_pid,
            [Pair(payout_asset_name, contract_treasury_asset_quantity)],
          ), Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    },
  )
}

fn get_user_change(burned_nfts_amount: Int, addr_pfx: ByteArray) -> Output {
  get_user_output(n2a_change_rate * burned_nfts_amount, addr_pfx)
}

fn get_user_output(payout_asset_amount: Int, addr_pfx: ByteArray) -> Output {
  Output {
    address: get_user_addr(addr_pfx),
    value: from_asset(payout_asset_pid, payout_asset_name, payout_asset_amount),
    datum: NoDatum,
    reference_script: None,
  }
}

fn get_owner_output(burned_chunks: Int) -> Output {
  Output {
    address: owner_address,
    value: from_lovelace(contract_treasury_lovelace_quantity * burned_chunks),
    datum: NoDatum,
    reference_script: None,
  }
}

fn get_contract_output(burned_nfts_amount: Int) -> Output {
  Output {
    address: contract_address,
    value: from_asset_list(
      [
        Pair(
          ada_policy_id,
          [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
        ),
        Pair(
          payout_asset_pid,
          [
            Pair(
              payout_asset_name,
              contract_treasury_asset_quantity - n2a_change_rate * burned_nfts_amount,
            ),
          ],
        ),
        // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
        Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
      ],
    ),
    datum: NoDatum,
    reference_script: None,
  }
}

fn get_burning(from: Int, to: Int, burned_chunks_amount: Int) -> Value {
  from_asset_list(
    [Pair(burn_nft_pid, generate_nft_list(from, to, burn_nft_name, -1))],
  )
    |> merge(
        if burned_chunks_amount > 0 {
          from_asset_list(
            [
              Pair(
                contract_policy_id,
                [Pair(contract_treasury_marker_name, -burned_chunks_amount)],
              ),
            ],
          )
        } else {
          zero
        },
      )
}

fn try(tx: Transaction, with_burning: Bool) -> Bool {
  // The transaction invokes both the `mint()` and `spend()` subvalidators.

  and {
    empowa_swap.empowa_swap.spend(
      None,
      redeemer: Exchange,
      contract_utxo: utxo_contract_ref,
      tx: tx,
    ),
    if with_burning {
      empowa_swap.empowa_swap.mint(
        redeemer: Exchange,
        contract_policy_id: contract_policy_id,
        tx: tx,
      )
    } else {
      True
    },
  }
}

test succeed_all_treasury_consumed_in_one_tx() {
  let user_input_0 =
    get_user_input_with_valid_nfts(from: 0, to: 10, addr_pfx: "0", None)
  let user_input_1 =
    get_user_input_with_valid_nfts(from: 11, to: 19, addr_pfx: "1", None)

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input_0 = get_contract_input()

  let contract_input_1 = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let burning = get_burning(from: 0, to: 19, burned_chunks_amount: 2)

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 11, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 9, addr_pfx: "1")

  let owner_output = get_owner_output(burned_chunks: 2)

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input_0, contract_input_1],
      outputs: [user_output_1, user_output_0, owner_output],
      mint: burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}

test succeed_exchange_treasury_part_consume() {
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    get_user_input_with_valid_nfts(
      from: 1,
      to: 3,
      addr_pfx: "0",
      Some(from_asset_list([Pair("any_another_nft", [Pair("any_asset", 10)])])),
    )
  let user_input_1 =
    get_user_input_with_valid_nfts(
      from: 4,
      to: 6,
      addr_pfx: "1",
      Some(from_asset_list([Pair("any_another_nft", [Pair("any_asset", 10)])])),
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    get_burning(from: 1, to: 1, burned_chunks_amount: 0)
      |> merge(get_burning(from: 3, to: 3, burned_chunks_amount: 0))
      |> merge(get_burning(from: 6, to: 6, burned_chunks_amount: 0))

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output = get_contract_output(burned_nfts_amount: 3)

  // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_1, user_output_0, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test succeed_exchange_with_payment_assets_in_inputs_come_to_3rd_address() {
  // What if the user already has some payment assets in their UTxO?
  // We can see them in the outputs, but we shouldn't treat them as a real payout!
  // If they come to an address not involved in the payouts, we are allowed to ignore them
  //
  //
  let user_own_payout_asset_quantity = 1000
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    get_user_input_with_valid_nfts(
      from: 1,
      to: 3,
      addr_pfx: "1",
      Some(
        from_asset_list(
          [
            Pair(
              payout_asset_pid,
              [Pair(payout_asset_name, user_own_payout_asset_quantity)],
            ),
          ],
        ),
      ),
    )

  let user_input_1 =
    get_user_input_with_valid_nfts(
      from: 4,
      to: 6,
      addr_pfx: "2",
      Some(from_asset_list([Pair("any_another_nft", [Pair("any_asset", 10)])])),
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    get_burning(from: 1, to: 1, burned_chunks_amount: 0)
      |> merge(get_burning(from: 3, to: 3, burned_chunks_amount: 0))
      |> merge(get_burning(from: 6, to: 6, burned_chunks_amount: 0))

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "1")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "2")

  let user_output_2 =
    get_user_output(user_own_payout_asset_quantity, addr_pfx: "0")

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_1, user_output_0, user_output_2, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test succeed_exchange_with_payment_assets_in_inputs_come_to_payout_involved_address() {
  // What if the user already has some payment assets in their UTxO?
  // We can see them in the outputs, but we shouldn't treat them as a real payout!
  // If they come to an address involved in the payouts, we have to account for them properly
  //
  //
  let user_own_payout_asset_quantity = 1000
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair(
              payout_asset_pid,
              [Pair(payout_asset_name, user_own_payout_asset_quantity)],
            ),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 =
    Output {
      address: get_user_addr("1"),
      value: from_asset(
        payout_asset_pid,
        payout_asset_name,
        n2a_change_rate + user_own_payout_asset_quantity,
      ),
      // ^ 1 NFT from the second addr was burned, but an existing `user_own_payout_asset_quantity` was added
      datum: NoDatum,
      reference_script: None,
    }

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_1, user_output_0, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test succeed_exchange_treasury_full_consume() {
  // What if the entire treasury is legitimately taken by the user?
  // Its marker should be burned, and the ADA should be sent to `owner_address`.
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 3_300)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_and_marker_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
        Pair(contract_policy_id, [Pair(contract_treasury_marker_name, -1)]),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The owner takes back the treasury ada
  let owner_output = get_owner_output(burned_chunks: 1)

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, user_output_1, owner_output],
      mint: nft_and_marker_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}

test succeed_exchange_treasury_hybrid_consume() {
  // What if multiple treasury UTXOs were provided as inputs?
  // Was this justified, or is it an attempt to lock them just for fun?
  // Are they sufficient to cover the payout?
  // How many should remain afterwards?
  //
  // If multiple treasury UTXOs were used as inputs, it means one was not enough,
  // so at most one should remain as output (the others have been fully consumed).
  // There must be no "excess" treasury UTXOs among them.
  // Its marker should be burned, and the ADA should be sent to `owner_address`.
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input_0 =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 1_000)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let contract_input_1 =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 2_500)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_and_marker_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
        Pair(contract_policy_id, [Pair(contract_treasury_marker_name, -1)]),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The owner takes back the treasury ada
  let owner_output = get_owner_output(burned_chunks: 1)
  // The contract takes back the treasury remaining UTXO
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ), Pair(payout_asset_pid, [Pair(payout_asset_name, 200)]),
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input_0, contract_input_1],
      outputs: [user_output_0, user_output_1, owner_output, contract_output],
      mint: nft_and_marker_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}

test succeed_exchange_extra_user_outputs() {
  // What if the transaction contains additional outputs to the users' addresses that provided the inputs?
  // This should not be a problem, since such behavior is normal for single-address wallets.
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )
  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 =
    Output {
      address: get_user_addr("1"),
      value: from_asset(
        payout_asset_pid,
        payout_asset_name,
        n2a_change_rate / 2,
      ),
      //^ 1 NFT from the second addr was burned
      datum: NoDatum,
      reference_script: None,
    }

  let user_output_2 =
    Output {
      address: get_user_addr("1"),
      value: from_asset(
        payout_asset_pid,
        payout_asset_name,
        n2a_change_rate / 2,
      ),
      //^ 1 NFT from the second addr was burned
      datum: NoDatum,
      reference_script: None,
    }

  let user_output_3 =
    Output {
      address: get_user_addr("1"),
      value: from_lovelace(10_000_000),
      datum: NoDatum,
      reference_script: None,
    }
  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [
        user_output_0, user_output_1, contract_output, user_output_2,
        user_output_3,
      ],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test succeed_exchange_single_address_wallet() {
  // What if the transaction contains additional outputs to the users' addresses that provided the inputs?
  // This should not be a problem, since such behavior is normal for single-address wallets.
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )
  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 3, addr_pfx: "0")

  // let user_output_1 =
  //   Output {
  //     address: get_user_addr("0"),
  //     value: from_asset(payout_asset_pid, payout_asset_name, n2a_change_rate),
  //     //^ 1 NFT from the second addr was burned
  //     datum: NoDatum,
  //     reference_script: None,
  //   }
  // let user_output_2 =
  //   Output {
  //     address: get_user_addr("1"),
  //     value: from_asset(
  //       payout_asset_pid,
  //       payout_asset_name,
  //       n2a_change_rate / 2,
  //     ),
  //     //^ 1 NFT from the second addr was burned
  //     datum: NoDatum,
  //     reference_script: None,
  //   }
  let user_output_3 =
    Output {
      address: get_user_addr("0"),
      value: from_lovelace(10_000_000),
      datum: NoDatum,
      reference_script: None,
    }
  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, contract_output, user_output_3],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_with_splitted_payment_assets_in_inputs_come_to_payout_involved_addresses() fail {
  // What if the user already has some payment assets in their UTxO?
  // We can see them in the outputs, but we shouldn't treat them as a real payout!
  // If they come to an address involved in the payouts, we have to account for them properly
  //
  //
  let user_own_payout_asset_quantity = 1000
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair(
              payout_asset_pid,
              [Pair(payout_asset_name, user_own_payout_asset_quantity)],
            ),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 =
    Output {
      address: get_user_addr("0"),
      value: from_asset(
        payout_asset_pid,
        payout_asset_name,
        n2a_change_rate * 2 + user_own_payout_asset_quantity / 2,
      ),
      //^ 2 NFTs from the first addr were burned, but an existing `user_own_payout_asset_quantity` was added
      datum: NoDatum,
      reference_script: None,
    }

  let user_output_1 =
    Output {
      address: get_user_addr("1"),
      value: from_asset(
        payout_asset_pid,
        payout_asset_name,
        n2a_change_rate + user_own_payout_asset_quantity / 2,
      ),
      // ^ 1 NFT from the second addr was burned, but an existing `user_own_payout_asset_quantity` was added
      datum: NoDatum,
      reference_script: None,
    }

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_1, user_output_0, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_no_payouts() fail {
  // What if the user creates an "empty" transaction with no payouts in order to lock the treasury UTXO?
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [Pair(payout_asset_name, contract_treasury_asset_quantity)],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [contract_input],
      outputs: [contract_output],
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_no_user_inputs() fail {
  // What if the user wants to get some funds from contract for free?
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user expects to receive EMP according to the established exchange rate.
  let user_output = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [contract_input],
      outputs: [user_output, contract_output],
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_no_nft() fail {
  // What if the user wants to get some funds from contract for free?
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let user_input =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_lovelace(10_000_000),
        datum: NoDatum,
        reference_script: None,
      },
    )
  let contract_input = get_contract_input()

  // The user expects to receive EMP according to the established exchange rate.
  let user_output = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input, contract_input],
      outputs: [user_output, contract_output],
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_before_start_time() fail {
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, user_output_1, contract_output],
      mint: nft_burning,
      validity_range: entirely_before(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_treasury_full_consume_marker_not_burned() fail {
  // What if the marker wasn't burned? The user could obtain it.

  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 3_300)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_and_marker_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  let user_output_2 =
    Output {
      address: get_user_addr("1"),
      value: from_asset(contract_policy_id, contract_treasury_marker_name, 1),
      //^ 1 NFT from the second addr was burned
      datum: NoDatum,
      reference_script: None,
    }

  // The owner takes back the treasury ada
  let owner_output = get_owner_output(burned_chunks: 1)

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, user_output_1, user_output_2, owner_output],
      mint: nft_and_marker_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}

test failed_exchange_treasury_hybrid_consume_split_contract_out() fail {
  // What if the user splits Contract's treasury rather than burn a consumed one?
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  //
  // What if multiple treasury UTXOs were provided as inputs?
  // Was this justified, or is it an attempt to lock them just for fun?
  // Are they sufficient to cover the payout?
  // How many should remain afterwards?
  //
  // If multiple treasury UTXOs were used as inputs, it means one was not enough,
  // so at most one should remain as output (the others have been fully consumed).
  // There must be no "excess" treasury UTXOs among them.
  // Its marker should be burned, and the ADA should be sent to `owner_address`.
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input_0 =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 1_000)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let contract_input_1 =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 2_500)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The owner takes back the treasury ada
  let owner_output = get_owner_output(burned_chunks: 1)
  // The contract takes back the splitted treasury remaining UTXO
  let contract_output_0 =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ), Pair(payout_asset_pid, [Pair(payout_asset_name, 100)]),
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  let contract_output_1 =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ), Pair(payout_asset_pid, [Pair(payout_asset_name, 100)]),
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input_0, contract_input_1],
      outputs: [
        user_output_0, user_output_1, owner_output, contract_output_0,
        contract_output_1,
      ],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}

test failed_exchange_treasury_hybrid_consume_redundant_treasury_input() fail {
  // What if multiple treasury UTXOs were provided as inputs?
  // Was this justified, or is it an attempt to lock them just for fun?
  // Are they sufficient to cover the payout?
  // How many should remain afterwards?
  //
  // If multiple treasury UTXOs were used as inputs, it means one was not enough,
  // so at most one should remain as output (the others have been fully consumed).
  // There must be no "excess" treasury UTXOs among them.
  // Its marker should be burned, and the ADA should be sent to `owner_address`.
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input_0 =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 1_000)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let contract_input_1 =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 2_500)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let contract_input_2 =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(
              ada_policy_id,
              [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
            ), Pair(payout_asset_pid, [Pair(payout_asset_name, 3_000)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_and_marker_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
        Pair(contract_policy_id, [Pair(contract_treasury_marker_name, -1)]),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The owner takes back the treasury ada
  let owner_output = get_owner_output(burned_chunks: 1)
  // The contract takes back the treasury remaining UTXO
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ), Pair(payout_asset_pid, [Pair(payout_asset_name, 3_200)]),
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [
        user_input_0, user_input_1, contract_input_0, contract_input_1,
        contract_input_2,
      ],
      outputs: [user_output_0, user_output_1, owner_output, contract_output],
      mint: nft_and_marker_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}

test failed_exchange_with_wrong_nft() fail {
  // What if the user tries to exchange an NFT with the wrong name? (e.g., "Empowa v1.1" instead of "Empowa v1.2")
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
                Pair(concat("Wrong NFT name", "01"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
            Pair(concat("Wrong NFT name", "01"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, user_output_1, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_illegal_minting_attempt() fail {
  // If we sign the minting transaction, the user could try to mint some free NFTs...
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
            Pair(concat(burn_nft_name, "07"), 1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 =
    Output {
      address: get_user_addr("0"),
      value: from_asset_list(
        [
          Pair(burn_nft_pid, [Pair(concat(burn_nft_name, "02"), 1)]),
          Pair("any_another_nft", [Pair("any_asset", 10)]),
          Pair(payout_asset_pid, [Pair(payout_asset_name, n2a_change_rate * 2)]),
        ],
      ),
      //^ 2 NFTs from the first addr were burned, payout tokens were added
      datum: NoDatum,
      reference_script: None,
    }

  let user_output_1 =
    Output {
      address: get_user_addr("1"),
      value: from_asset_list(
        [
          Pair(
            burn_nft_pid,
            [
              Pair(concat(burn_nft_name, "04"), 1),
              Pair(concat(burn_nft_name, "05"), 1),
              Pair(concat(burn_nft_name, "07"), 1),
            ],
          ),
          Pair("any_another_nft", [Pair("any_asset", 10)]),
          Pair(payout_asset_pid, [Pair(payout_asset_name, n2a_change_rate)]),
        ],
      ),
      //^ 1 NFT from the second addr was burned, and one more MINTED(!)
      datum: NoDatum,
      reference_script: None,
    }

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, user_output_1, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_treasury_part_consume_ada_stealing() fail {
  // What if the user tries to withdraw a small excess of base ADA from the `Treasury_UTxO`?
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(ada_policy_id, [Pair(ada_asset_name, 5_000_000)]),
            Pair(
              payout_asset_pid,
              [Pair(payout_asset_name, contract_treasury_asset_quantity)],
            ),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "1")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "0")

  let user_output_2 =
    Output {
      address: get_user_addr("0"),
      value: from_lovelace(3_000_000),
      //^ ada from treasury UTxO
      datum: NoDatum,
      reference_script: None,
    }

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(ada_policy_id, [Pair(ada_asset_name, 2_000_000)]),
          // ^ base ada reduced by the user
          Pair(
            payout_asset_pid,
            [
              Pair(
                payout_asset_name,
                contract_treasury_asset_quantity - n2a_change_rate * 3,
              ),
            ],
          ),
          // ^ 3 NFTs were burned; the treasury balance was reduced accordingly.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_1, user_output_0, user_output_2, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test failed_exchange_treasury_full_consume_ada_stealing() fail {
  // What if the entire treasury is legitimately taken by the user?
  // Its marker should be burned, and the ADA should be sent to `owner_address`.
  // But what if the user takes it as their change?
  //
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input =
    Input(
      utxo_contract_ref,
      Output {
        address: contract_address,
        value: from_asset_list(
          [
            Pair(ada_policy_id, [Pair(ada_asset_name, 5_000_000)]),
            Pair(payout_asset_pid, [Pair(payout_asset_name, 3_300)]),
            Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_and_marker_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
        Pair(contract_policy_id, [Pair(contract_treasury_marker_name, -1)]),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  let user_output_2 =
    Output {
      address: get_user_addr("1"),
      value: from_lovelace(4_000_000),
      //^ 4ADA stealed
      datum: NoDatum,
      reference_script: None,
    }

  // The owner takes back the treasury ada (reduced by user)
  let owner_output =
    Output {
      address: owner_address,
      value: from_lovelace(1_000_000),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, user_output_1, user_output_2, owner_output],
      mint: nft_and_marker_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}

test failed_exchange_fake_payout() fail {
  // What if the user's outputs contain only their own EMP, but in the correct total amount?
  // The user provides their own UTXOs as inputs, some of which contain assets with names starting with `burn_nft_pid.burn_nft_name*`.
  let user_input_0 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("0"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "01"), 1),
                Pair(concat(burn_nft_name, "02"), 1),
                Pair(concat(burn_nft_name, "03"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
            Pair(
              payout_asset_pid,
              [Pair(payout_asset_name, n2a_change_rate * 3)],
            ),
          ],
        ),
        //^ user already have some payout asset
        datum: NoDatum,
        reference_script: None,
      },
    )

  let user_input_1 =
    Input(
      utxo_default_ref,
      Output {
        address: get_user_addr("1"),
        value: from_asset_list(
          [
            Pair(
              burn_nft_pid,
              [
                Pair(concat(burn_nft_name, "04"), 1),
                Pair(concat(burn_nft_name, "05"), 1),
                Pair(concat(burn_nft_name, "06"), 1),
              ],
            ),
            Pair("any_another_nft", [Pair("any_asset", 10)]),
          ],
        ),
        datum: NoDatum,
        reference_script: None,
      },
    )

  // The contract provides its own UTXOs as inputs, containing enough EMP to cover the user's payouts.
  let contract_input = get_contract_input()

  // The user requests to burn some of their NFTs (not necessarily all of them).
  let nft_burning =
    from_asset_list(
      [
        Pair(
          burn_nft_pid,
          [
            Pair(concat(burn_nft_name, "01"), -1),
            Pair(concat(burn_nft_name, "03"), -1),
            Pair(concat(burn_nft_name, "06"), -1),
          ],
        ),
      ],
    )

  // The user expects to receive EMP according to the established exchange rate.
  let user_output_0 = get_user_change(burned_nfts_amount: 2, addr_pfx: "0")

  let user_output_1 = get_user_change(burned_nfts_amount: 1, addr_pfx: "1")

  // The contract expects the change (leftover EMP) to be returned to a treasury UTXO, marked with a treasury marker.
  let contract_output =
    Output {
      address: contract_address,
      value: from_asset_list(
        [
          Pair(
            ada_policy_id,
            [Pair(ada_asset_name, contract_treasury_lovelace_quantity)],
          ),
          Pair(
            payout_asset_pid,
            [Pair(payout_asset_name, contract_treasury_asset_quantity)],
          ),
          // ^ 3 NFTs were burned; But the treasury balance was not reduced accordingly. User got their own asset back.
          Pair(contract_policy_id, [Pair(contract_treasury_marker_name, 1)]),
        ],
      ),
      datum: NoDatum,
      reference_script: None,
    }

  try(
    Transaction {
      ..placeholder,
      inputs: [user_input_0, user_input_1, contract_input],
      outputs: [user_output_0, user_output_1, contract_output],
      mint: nft_burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: False,
  )
}

test succeed_real_case_simulation() {
  let contract_inputs =
    [7700, 11000, 11000]
      |> map(
          fn(emp_amount) {
            Input(
              utxo_contract_ref,
              Output {
                address: contract_address,
                value: from_asset_list(
                  [
                    Pair(
                      payout_asset_pid,
                      [Pair(payout_asset_name, emp_amount)],
                    ),
                    Pair(
                      contract_policy_id,
                      [Pair(contract_treasury_marker_name, 1)],
                    ),
                  ],
                ),
                datum: NoDatum,
                reference_script: None,
              },
            )
          },
        )

  let user_inputs =
    [
      get_user_input_with_valid_nfts(from: 0, to: 8, addr_pfx: "0", None),
      get_user_input_with_valid_nfts(from: 9, to: 17, addr_pfx: "1", None),
      get_user_input_with_valid_nfts(from: 18, to: 26, addr_pfx: "2", None),
    ]

  let user_outputs =
    [
      get_user_change(burned_nfts_amount: 9, addr_pfx: "0"),
      get_user_change(burned_nfts_amount: 9, addr_pfx: "1"),
      get_user_change(burned_nfts_amount: 9, addr_pfx: "2"),
    ]

  let burning = get_burning(from: 0, to: 26, burned_chunks_amount: 3)

  let owner_output = get_owner_output(burned_chunks: 3)

  try(
    Transaction {
      ..placeholder,
      inputs: list.concat(user_inputs, contract_inputs),
      outputs: [owner_output, ..user_outputs],
      mint: burning,
      validity_range: entirely_after(start_change_time),
    },
    with_burning: True,
  )
}
