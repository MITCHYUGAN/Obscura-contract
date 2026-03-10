use starknet::ContractAddress;
use snforge_std::{
    declare, ContractClassTrait, DeclareResultTrait, stop_cheat_caller_address, start_cheat_caller_address
};

use strkbtc_private_payments::mock_erc20::{IMockERC20Dispatcher, IMockERC20DispatcherTrait};
use strkbtc_private_payments::interfaces::{IShieldedPoolDispatcher, IShieldedPoolDispatcherTrait};


// -------------------------- Test helpers 

// Deploy the mock ERC20 token. Returns its address.
fn deploy_token() -> ContractAddress {
    let contract = declare("MockERC20").expect('deploy failed').contract_class();
    let (address, _) = contract.deploy(@array![]).expect('deploy failed');
    address
}

// Deploy the shielded pool, telling it which token to use.
fn deploy_pool(token_address: ContractAddress) -> ContractAddress {
    let contract = declare("ShieldedPool").expect('deploy failed').contract_class();

    // Constructor takes token_address as ContractAddress (a felt252 under the hood)
    let constructor_args = array![token_address.into()];
    let (address, _) = contract.deploy(@constructor_args).expect('deploy failed');
    address
}

// Shorthand: give `user` some tokens and approve `spender` to use them
fn fund_and_approve(
    token: IMockERC20Dispatcher,
    user: ContractAddress,
    spender: ContractAddress,
    amount: u256,
) {
    // Mint tokens to user (no caller restriction on mint)
    token.mint(user, amount);

    // Approve pool to pull tokens — must be called AS the user
    start_cheat_caller_address(token.contract_address, user);
    token.approve(spender, amount);
    stop_cheat_caller_address(token.contract_address);
}

// Helper: create a test address from a number
fn addr(n: felt252) -> ContractAddress {
    n.try_into().unwrap()
}


// -------------------------- TEST 1: Deposit
// A user deposits tokens into the pool.
// Their wallet balance should decrease, shielded balance should increase.

#[test]
fn test_deposit() {
    let token_address = deploy_token();
    let pool_address = deploy_pool(token_address);

    let token = IMockERC20Dispatcher { contract_address: token_address };
    let pool = IShieldedPoolDispatcher { contract_address: pool_address };

    let user = addr(0x1);
    let deposit_amount: u256 = 1000;

    // Give user tokens and approve pool
    fund_and_approve(token, user, pool_address, deposit_amount);

    // Confirm user has tokens before deposit
    assert(token.balance_of(user) == deposit_amount, 'User should have tokens');

    // Deposit as user
    start_cheat_caller_address(pool_address, user);
    pool.deposit(deposit_amount);
    stop_cheat_caller_address(pool_address);

    // User's wallet balance should now be 0
    assert(token.balance_of(user) == 0, 'Wallet should be empty');

    // User's shielded balance should be the deposit amount
    assert(pool.get_shielded_balance(user) == deposit_amount, 'Shielded balance wrong');

    // Pool should hold the tokens
    assert(token.balance_of(pool_address) == deposit_amount, 'Pool should hold tokens');
    assert(pool.get_pool_balance() == deposit_amount, 'Pool balance wrong');

}


// -------------------------- TEST 2: Private transfer
// Alice deposits, then privately sends to Bob.
// No event is emitted — we just check balances changed correctly.

#[test]
fn test_private_transfer() {
    let token_address = deploy_token();
    let pool_address = deploy_pool(token_address);

    let token = IMockERC20Dispatcher { contract_address: token_address };
    let pool = IShieldedPoolDispatcher { contract_address: pool_address };

    let alice = addr(0x1);
    let bob = addr(0x2);
    let deposit_amount: u256 = 1000;
    let transfer_amount: u256 = 400;

    // Alice funds and deposits
    fund_and_approve(token, alice, pool_address, deposit_amount);
    start_cheat_caller_address(pool_address, alice);
    pool.deposit(deposit_amount);

    // Alice privately transfers to Bob — still as Alice
    pool.private_transfer(bob, transfer_amount);
    stop_cheat_caller_address(pool_address);

    // Alice should have deposit_amount - transfer_amount
    assert(
        pool.get_shielded_balance(alice) == deposit_amount - transfer_amount,
        'Alice balance wrong'
    );

    // Bob should have transfer_amount
    assert(pool.get_shielded_balance(bob) == transfer_amount, 'Bob balance wrong');

    // Pool still holds all the tokens — nothing left the contract
    assert(token.balance_of(pool_address) == deposit_amount, 'Pool total wrong');
}


// -------------------------- TEST 3: Batch transfer
// Alice deposits, then privately sends to Bob and Charlie in one call.
// No event is emitted — we just check balances changed correctly.

#[test]
fn test_batch_transfer() {
     let token_address = deploy_token();
    let pool_address = deploy_pool(token_address);

    let token = IMockERC20Dispatcher { contract_address: token_address };
    let pool = IShieldedPoolDispatcher { contract_address: pool_address };

    let alice = addr(0x1);
    let bob = addr(0x2);
    let charlie = addr(0x3);
    let deposit_amount: u256 = 1000;

    fund_and_approve(token, alice, pool_address, deposit_amount);

    start_cheat_caller_address(pool_address, alice);
    pool.deposit(deposit_amount);

    // Alice sends 300 to Bob and 500 to Charlie
    pool.batch_transfer(array![bob, charlie], array![300, 500]);
    stop_cheat_caller_address(pool_address);

    assert(pool.get_shielded_balance(alice) == 200, 'Alice balance wrong');
    assert(pool.get_shielded_balance(bob) == 300, 'Bob balance wrong');
    assert(pool.get_shielded_balance(charlie) == 500, 'Charlie balance wrong');

    // Total in pool unchanged
    assert(pool.get_pool_balance() == deposit_amount, 'Pool total wrong');
}


// -------------------------- TEST 4: Withdraw
// Bob receives a private transfer then withdraws to his wallet.

#[test]
fn test_withdraw(){
    let token_address = deploy_token();
    let pool_address = deploy_pool(token_address);

    let token = IMockERC20Dispatcher { contract_address: token_address };
    let pool = IShieldedPoolDispatcher { contract_address: pool_address };

    let alice = addr(0x1);
    let bob = addr(0x2);
    let deposit_amount: u256 = 1000;
    let transfer_amount: u256 = 400;

    // Alice deposits
    fund_and_approve(token, alice, pool_address, deposit_amount);
    start_cheat_caller_address(pool_address, alice);
    pool.deposit(deposit_amount);

    // Alice privately sends to Bob
    pool.private_transfer(bob, transfer_amount);
    stop_cheat_caller_address(pool_address);

    // Bob withdraws his shielded balance to his wallet
    start_cheat_caller_address(pool_address, bob);
    pool.withdraw(transfer_amount);
    stop_cheat_caller_address(pool_address);

    // Bob's wallet should now have the tokens
    assert(token.balance_of(bob) == transfer_amount, 'Bob wallet wrong');

    // Bob's shielded balance should be 0
    assert(pool.get_shielded_balance(bob) == 0, 'Bob shielded wrong');

    // Pool balance reduced
    assert(pool.get_pool_balance() == deposit_amount - transfer_amount, 'Pool balance wrong');
}

// -------------------------- TEST 5: Cannot overdraft shielded balance

#[test]
#[should_panic(expected: 'Insufficient shielded balance')]
fn test_cannot_overdraft() {
    let token_address = deploy_token();
    let pool_address = deploy_pool(token_address);

    let token = IMockERC20Dispatcher { contract_address: token_address };
    let pool = IShieldedPoolDispatcher { contract_address: pool_address };

    let alice = addr(0x1);
    let bob = addr(0x2);

    fund_and_approve(token, alice, pool_address, 500);
    start_cheat_caller_address(pool_address, alice);
    pool.deposit(500);

    // Try to send more than Alice has — should panic
    pool.private_transfer(bob, 600);
    stop_cheat_caller_address(pool_address);
}


// -------------------------- TEST 6: Cannot deposit without approval

#[test]
#[should_panic(expected: 'ERC20: insufficient allowance')]
fn test_deposit_requires_approval() {
    let token_address = deploy_token();
    let pool_address = deploy_pool(token_address);

    let token = IMockERC20Dispatcher { contract_address: token_address };
    let pool = IShieldedPoolDispatcher { contract_address: pool_address };

    let alice = addr(0x1);

    // Mint tokens but do NOT approve the pool
    token.mint(alice, 500);

    // Deposit should fail — no approval given
    start_cheat_caller_address(pool_address, alice);
    pool.deposit(500);
    stop_cheat_caller_address(pool_address);
}
