// ShieldedPool Contract
// Privacy model:
// - Deposits and withdrawals are PUBLIC (events emitted, visible on-chain)
// - Internal transfers are PRIVATE (no events, no on-chain trace)

// How privacy works:
// Once tokens enter the pool, the contract owns them.
// Internal accounting (shielded_balances) tracks who owns what INSIDE the pool.
// But this accounting emits no events — so observers can't trace internal movements.

// What the public sees: "someone deposited X" and "someone withdrew Y"
// What the public does NOT see: who paid whom inside the pool, or how much

// use starknet::ContractAddress;
// use strkbtc_private_payments::interfaces::IShieldedPool;

#[starknet::contract]
pub mod ShieldedPool {
    use starknet::ContractAddress;
    use starknet::get_caller_address;
    use starknet::get_contract_address;
    use starknet::storage::{
        StoragePointerReadAccess, StoragePointerWriteAccess, StorageMapReadAccess,
        StorageMapWriteAccess, Map
    };

    // We call transfer_from and transfer on the token contract using this interface
    use strkbtc_private_payments::mock_erc20::{IMockERC20Dispatcher, IMockERC20DispatcherTrait};

    // ---------------------- Storage
    #[storage]
    struct Storage {
        // The ERC20 token this pool accepts (strkBTC on testnet, mock in tests)
        token_address: ContractAddress,
        
        // Each user's private balance inside the pool.
        // This is the core private ledger — never exposed via events.
        shielded_balances: Map<ContractAddress, u256>,

        // Total tokens the pool contract holds.
        // Should always equal sum of all shielded_balances.
        total_pool_balance: u256,
    }


    // ---------------------- Events 
    // — only deposit and withdrawal are public. 
    // - private_transfer and batch_transfer emit NOTHING
    #[event]
    #[derive(Drop, starknet::Event)]
    enum Event {
        Deposited: Deposited,
        Withdrawn: Withdrawn,
    }

    // Public: someone deposited into the pool
    #[derive(Drop, starknet::Event)]
    struct Deposited {
        #[key]
        depositor: ContractAddress,
        amount: u256,
    }

    // Public: someone withdrew from the pool
    #[derive(Drop, starknet::Event)]
    struct Withdrawn {
        #[key]
        withdrawer: ContractAddress,
        amount: u256,
    }

    // ---------------------- Constructor — sets which token this pool accepts    
    #[constructor]
    fn constructor(ref self: ContractState, token_address: ContractAddress) {
        self.token_address.write(token_address);
        self.total_pool_balance.write(0);
    }

    // ---------------------- External functions (implementing IShieldedPool)
    #[abi(embed_v0)]
    impl ShieldedPoolImpl of strkbtc_private_payments::interfaces::IShieldedPool<ContractState> {
        // DEPOSIT --------------------
        // Pulls tokens from caller's wallet into the pool.
        // Caller must call token.approve(pool_address, amount) first.
        // Emits: Deposited event (public)
        fn deposit(ref self: ContractState, amount: u256) {
            assert(amount > 0, 'Amount must be greater than 0');

            let caller = get_caller_address();
            let this = get_contract_address();
            let token = self._get_token();

            // Check caller actually has enough balance
            let caller_balance = token.balance_of(caller);
            assert(caller_balance >= amount, 'Insufficient token balance');

            // Pull tokens from caller into this contract
            // This will fail if caller hasn't approved us first
            token.transfer_from(caller, this, amount);

            // Credit the caller's shielded balance
            let current = self.shielded_balances.read(caller);
            self.shielded_balances.write(caller, current + amount);

            // Update pool total
            let pool_total = self.total_pool_balance.read();
            self.total_pool_balance.write(pool_total + amount);

            // Emit public event — observers know A deposit happened, not who will receive it
            self.emit(Deposited { depositor: caller, amount });
        }

        // PRIVATE TRANSFER --------------------
        // Moves tokens from caller's shielded balance to recipient's shielded balance.
        // NO EVENT EMITTED — this is the core privacy feature.
        // Observers cannot see this happened at all.
        fn private_transfer(ref self: ContractState, recipient: ContractAddress, amount: u256){
            assert(amount > 0, 'Amount must be greater than 0');

            let caller = get_caller_address();

            // Ensure caller has enough shielded balance
            let caller_balance = self.shielded_balances.read(caller);
            assert(caller_balance >= amount, 'Insufficient shielded balance');

            // Deduct from sender
            self.shielded_balances.write(caller, caller_balance - amount);

            // Credit recipient
            let recipient_balance = self.shielded_balances.read(recipient);
            self.shielded_balances.write(recipient, recipient_balance + amount);

            // NO self.emit() here — intentional, this is what makes it private
        }

        // BATCH TRANSFER --------------------
        // Same as private_transfer but to multiple recipients at once.
        // Also emits NO events.
        // Observers cannot see this happened at all.
        fn batch_transfer(
            ref self: ContractState,
            recipients: Array<ContractAddress>,
            amounts: Array<u256>
        ) {
            let n = recipients.len();
            assert(n > 0, 'Empty recipients');
            assert(n == amounts.len(), 'Length mismatch');

            let caller = get_caller_address();

            // First pass: sum total to check balance once upfront
            let mut total_out: u256 = 0;
            for i in 0..n {
                total_out += *amounts.at(i);
            };

            let caller_balance = self.shielded_balances.read(caller);
            assert(caller_balance >= total_out, 'Insufficient shielded balance');

            // Deduct total from sender upfront
            self.shielded_balances.write(caller, caller_balance - total_out);

            // Second pass: credit each recipient
            for j in 0..n {
                let recipient = *recipients.at(j);
                let amount = *amounts.at(j);
                let recipient_balance = self.shielded_balances.read(recipient);
                self.shielded_balances.write(recipient, recipient_balance + amount);
            };

            // NO self.emit() — intentional
        }


        // WITHDRAW --------------------
        // Moves tokens from caller's shielded balance back to their wallet.
        // Emits: Withdrawn event (public)
        fn withdraw(ref self: ContractState, amount: u256) {
            assert(amount > 0, 'Amount must be greater than 0');

            let caller = get_caller_address();

            // Check shielded balance
            let shielded = self.shielded_balances.read(caller);
            assert(shielded >= amount, 'Insufficient shielded balance');

            // Deduct from shielded balance first (checks-effects-interactions pattern)
            self.shielded_balances.write(caller, shielded - amount);

            // Update pool total
            let pool_total = self.total_pool_balance.read();
            self.total_pool_balance.write(pool_total - amount);

            // Send tokens back to caller's wallet
            let token = self._get_token();
            token.transfer(caller, amount);

            // Public event — observers know A withdrawal happened
            self.emit(Withdrawn { withdrawer: caller, amount });
        }

        // READ: ------- shielded balance of any address
        fn get_shielded_balance(self: @ContractState, user: ContractAddress) -> u256 {
            self.shielded_balances.read(user)
        }

        // READ: ------- total tokens held by the pool
        fn get_pool_balance(self: @ContractState) -> u256 {
            self.total_pool_balance.read()
        }

        // READ: ------- which token this pool uses
        fn get_token_address(self: @ContractState) -> ContractAddress {
            self.token_address.read()
        }
    }


    // ---------------------- Internal helpers
    #[generate_trait]
    impl InternalImpl of InternalTrait {
        // Returns a dispatcher to call the token contract
        fn _get_token(self: @ContractState) -> IMockERC20Dispatcher {
            IMockERC20Dispatcher { contract_address: self.token_address.read() }
        }
    }
}