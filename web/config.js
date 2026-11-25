// Every address the page reads. The first factory on a chain is the one new registrations go to; older ones are read
// for their history.
export const NETWORKS = {
  testnet: {
    label: 'Testnet',
    watcher: { id: 5318007, name: 'Reactive Lasna', rpc: ['https://lasna-rpc.rnk.dev/'], explorer: 'https://lasna.reactscan.net',
      address: '0x9E3ebFf3A9cA30e9896FE887e9aa986C13adED10', currency: 'lREACT' },
    chains: [
      { id: 84532, name: 'Base Sepolia', rpc: ['https://base-sepolia-rpc.publicnode.com', 'https://base-sepolia.gateway.tenderly.co'], explorer: 'https://sepolia.basescan.org',
        fromBlock: 63185000n, minFunding: '0.001',
        factories: ['0x06bb4cDfE5B8DE7Faa68b60faC93f0eAe060D451', '0xC889a128D62fAb8F6a6d0fCC3cc64aA3873102Fe'] },
      { id: 11155111, name: 'Ethereum Sepolia', rpc: ['https://sepolia.gateway.tenderly.co', 'https://ethereum-sepolia-rpc.publicnode.com'], explorer: 'https://sepolia.etherscan.io',
        fromBlock: 12207800n, minFunding: '0',
        factories: ['0x5c4a2357bC72A3f554aE80BDcA45dDE0De8cf901'] },
    ],
  },
};
