// Every address the page reads. The first factory on a chain is the one new registrations go to; older ones are read
// for their history. Earlier deployments are listed in the README.
export const NETWORKS = {
  testnet: {
    label: 'Testnet',
    watcher: { id: 5318007, name: 'Reactive Lasna', rpc: ['https://lasna-rpc.rnk.dev/'], explorer: 'https://lasna.reactscan.net',
      address: '0xfDdDa7D2a52127443D02812b7A8680f052f1173c', currency: 'lREACT', policyRouting: false },
    chains: [
      { id: 84532, name: 'Base Sepolia', rpc: ['https://base-sepolia-rpc.publicnode.com', 'https://base-sepolia.gateway.tenderly.co'], explorer: 'https://sepolia.basescan.org',
        fromBlock: 63492594n, minFunding: '0.001',
        factories: ['0x98fFbaA2edD8F123986bDe968e8B4E5879733b77'] },
      { id: 11155111, name: 'Ethereum Sepolia', rpc: ['https://sepolia.gateway.tenderly.co', 'https://ethereum-sepolia-rpc.publicnode.com'], explorer: 'https://sepolia.etherscan.io',
        fromBlock: 12210404n, minFunding: '0.001',
        factories: ['0x0c26d1b94621cd8e3965A01F77dcD684E038B503'] },
    ],
  },
};
