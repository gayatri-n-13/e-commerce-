import { useState, useEffect } from "react";
import { ethers } from "ethers";

// Replace with your deployed contract address + ABI
import contractABI from "@/abi/SimpleEcommerce.json";
const CONTRACT_ADDRESS = "0x559106c516BdACC8DEeafB1365B28A893A7c1615";

export default function Home() {
  const [provider, setProvider] = useState<ethers.BrowserProvider | null>(null);
  const [signer, setSigner] = useState<ethers.Signer | null>(null);
  const [account, setAccount] = useState<string | null>(null);
  const [contract, setContract] = useState<ethers.Contract | null>(null);
  const [products, setProducts] = useState<any[]>([]);

  const [newProduct, setNewProduct] = useState({
    price: "",
    stock: "",
    cid: "",
    metadataHash:
      "0x0000000000000000000000000000000000000000000000000000000000000000",
  });

  // Connect wallet
  async function connectWallet() {
    if (typeof window !== "undefined" && (window as any).ethereum) {
      const provider = new ethers.BrowserProvider((window as any).ethereum);
      await provider.send("eth_requestAccounts", []); // MetaMask popup
      const signer = await provider.getSigner();

      setProvider(provider);
      setSigner(signer);
      setAccount(await signer.getAddress());

      const contract = new ethers.Contract(CONTRACT_ADDRESS, contractABI, signer);
      setContract(contract);
    } else {
      alert("MetaMask not found! Please install it.");
    }
  }

  // Load products
  async function loadProducts() {
    if (!contract) return;
    const total = await contract.totalProducts();
    const ids = await contract.getAllProductIds(0, total);

    const prods: any[] = [];
    for (let id of ids) {
      const p = await contract.getProduct(id);
      prods.push({
        id: p[0].toString(),
        seller: p[1],
        price: ethers.formatEther(p[2]),
        stock: p[3].toString(),
        cid: p[4],
        metadataHash: p[5],
        active: p[6],
      });
    }
    setProducts(prods);
  }

  // Add product
  async function addProduct() {
    if (!contract) return;
    const tx = await contract.addProduct(
      ethers.parseEther(newProduct.price),
      Number(newProduct.stock),
      newProduct.cid,
      newProduct.metadataHash
    );
    await tx.wait();
    loadProducts();
  }

  // Buy product
  async function buyProduct(id: string, priceEth: string) {
    if (!contract) return;
    const metadataUri = "ipfs://QmTestOrderCIDHere"; // test URI
    const tx = await contract.buy(id, 1, metadataUri, {
      value: ethers.parseEther(priceEth),
    });
    await tx.wait();
    alert("✅ Purchase complete! Check your wallet for receipt NFT.");
    loadProducts();
  }

  useEffect(() => {
    if (contract) loadProducts();
  }, [contract]);

  return (
    <div className="min-h-screen bg-black text-white p-8">
      <h1 className="text-4xl font-bold mb-4">⚡ Web3 E-Commerce</h1>

      {!account ? (
        <button
          onClick={connectWallet}
          className="bg-purple-600 px-4 py-2 rounded-xl shadow-lg hover:bg-purple-800"
        >
          Connect Wallet
        </button>
      ) : (
        <p>Connected: {account}</p>
      )}

      {/* Add product form */}
      {account && (
        <div className="bg-gray-900 p-4 rounded-xl mt-6">
          <h2 className="text-2xl mb-2">Add Product</h2>
          <input
            placeholder="Price in ETH"
            className="text-black p-2 m-1"
            onChange={(e) =>
              setNewProduct({ ...newProduct, price: e.target.value })
            }
          />
          <input
            placeholder="Stock"
            className="text-black p-2 m-1"
            onChange={(e) =>
              setNewProduct({ ...newProduct, stock: e.target.value })
            }
          />
          <input
            placeholder="IPFS CID"
            className="text-black p-2 m-1"
            onChange={(e) =>
              setNewProduct({ ...newProduct, cid: e.target.value })
            }
          />
          <button
            onClick={addProduct}
            className="bg-green-600 px-4 py-2 rounded-xl shadow-lg hover:bg-green-800"
          >
            Add Product
          </button>
        </div>
      )}

      {/* Product list */}
      <div className="grid grid-cols-1 md:grid-cols-3 gap-4 mt-8">
        {products.map((p) => (
          <div key={p.id} className="bg-gray-800 p-4 rounded-xl shadow-xl">
            <h3 className="text-xl font-bold">Product #{p.id}</h3>
            <p>
              Seller: {p.seller.slice(0, 6)}…{p.seller.slice(-4)}
            </p>
            <p>Price: {p.price} ETH</p>
            <p>Stock: {p.stock}</p>
            <p>Active: {p.active ? "Yes" : "No"}</p>
            {p.active && (
              <button
                onClick={() => buyProduct(p.id, p.price)}
                className="bg-blue-600 px-4 py-2 rounded-lg mt-2 hover:bg-blue-800"
              >
                Buy Now
              </button>
            )}
          </div>
        ))}
      </div>
    </div>
  );
}
