// Every address the page reads. The first factory on a chain is the one new registrations go to; older ones are read
// for their history. Earlier deployments are listed in the README.
export const NETWORKS = {
  testnet: {
    label: 'Testnet',
    watcher: { id: 5318007, name: 'Reactive Lasna', rpc: ['https://lasna-rpc.rnk.dev/'], explorer: 'https://lasna.reactscan.net',
      address: '0x629789A7692F75CDcD7249F3c0ef6B0332f1B57F', currency: 'lREACT', policyRouting: true },
    chains: [
      { id: 84532, name: 'Base Sepolia', rpc: ['https://base-sepolia-rpc.publicnode.com', 'https://base-sepolia.gateway.tenderly.co'], explorer: 'https://sepolia.basescan.org',
        fromBlock: 64363100n, minFunding: '0.001',
        factories: ['0x87CC7ba7760e65F29F377ee4b10e157e179A95c2'] },
      { id: 11155111, name: 'Ethereum Sepolia', rpc: ['https://sepolia.gateway.tenderly.co', 'https://ethereum-sepolia-rpc.publicnode.com'], explorer: 'https://sepolia.etherscan.io',
        fromBlock: 12224250n, minFunding: '0.001',
        factories: ['0x2a91957752390A8e0B9915Ac4a7c410be4Ee7f2A'] },
    ],
  },
};
