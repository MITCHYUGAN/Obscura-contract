use starknet::ContractAddress;

// The interface for our ShieldedPool contract.
// This defines every function the outside world can call.

#[starknet::interface]
pub trait IShieldedPool<TContractState> {
    // Deposit `amount` of strkBTC from caller's wallet into the shielded pool.
    // Caller must have approved this contract to spend `amount` beforehand.
    fn deposit(ref self: TContractState, amount: u256);

    // Transfer `amount` from caller's shielded balance to `recipient`'s shielded balance.
    // This emits NO event — that's the privacy.
    fn private_transfer(ref self: TContractState, recipient: ContractAddress, amount: u256);

    // Transfer to multiple recipients in one call.
    // recipients and amounts must be same length.
    fn batch_transfer(
        ref self: TContractState,
        recipients: Array<ContractAddress>,
        amounts: Array<u256>
    );

    // Withdraw `amount` from caller's shielded balance back to their wallet.
    fn withdraw(ref self: TContractState, amount: u256);

    // Read caller's shielded balance. 
    // In a real ZK system this would be private — for MVP it's readable.
    fn get_shielded_balance(self: @TContractState, user: ContractAddress) -> u256;

    // Read the total tokens held by this pool contract.
    fn get_pool_balance(self: @TContractState) -> u256;

    // Read what token this pool accepts.
    fn get_token_address(self: @TContractState) -> ContractAddress;

}