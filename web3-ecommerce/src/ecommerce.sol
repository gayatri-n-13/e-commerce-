// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/Pausable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import "@openzeppelin/contracts/utils/Counters.sol";

contract SimpleEcommerce is Ownable, Pausable, ReentrancyGuard, ERC721 {
    using Counters for Counters.Counter;
    error NotSeller();
    error InvalidArgs();
    error OutOfStock();
    error WrongPrice();
    error InactiveProduct();
    error TransferFailed();
    error NotProductOwner();

    event ProductAdded(uint256 indexed id, address indexed seller, uint256 priceWei, uint256 stock, string cid, bytes32 metadataHash);
    event ProductUpdated(uint256 indexed id, uint256 priceWei, uint256 stock, bool active, string cid, bytes32 metadataHash);
    event ProductRestocked(uint256 indexed id, uint256 added);
    event ProductPurchased(uint256 indexed id, address indexed buyer, uint256 quantity, uint256 totalPaidWei, uint256 orderId);
    event FeeUpdated(uint96 feeBps, address feeRecipient);
    event Withdrawal(address indexed account, uint256 amount);

   

    // Fee settings
    uint96 public feeBps;
    address public feeRecipient;

    // Pull payments
    mapping(address => uint256) public balances;

    // Products
    struct Product {
        uint256 id;
        address seller;
        uint256 priceWei;
        uint256 stock;
        string cid;
        bytes32 metadataHash;
        bool active;
    }

    // product id => Product
    mapping(uint256 => Product) private _products;
    // list of product ids (for enumeration)
    uint256[] private _productIds;
    // seller => product ids
    mapping(address => uint256[]) private _productsBySeller;
    // existence mapping for quick checks (productId => exists)
    mapping(uint256 => bool) private _exists;

    Counters.Counter private _nextProductId;
    Counters.Counter private _nextOrderId;

    /* ========== CONSTRUCTOR ========== */

    constructor(uint96 _feeBps, address _feeRecipient) ERC721("EcomOrderReceipt", "EOR") Ownable(msg.sender) {
        require(_feeBps <= 10_000, "fee > 100%");
        feeBps = _feeBps;
        feeRecipient = _feeRecipient;
        // start product IDs from 1
        _nextProductId.increment();
        _nextOrderId.increment();
        emit FeeUpdated(_feeBps, _feeRecipient);
    }

    /* ========== ADMIN: FEES & PAUSE ========== */

    function setFee(uint96 _feeBps, address _feeRecipient) external onlyOwner {
        require(_feeBps <= 10_000, "fee > 100%");
        feeBps = _feeBps;
        feeRecipient = _feeRecipient;
        emit FeeUpdated(_feeBps, _feeRecipient);
    }

    function pause() external onlyOwner {
        _pause();
    }
    function unpause() external onlyOwner {
        _unpause();
    }

    /* ========== PRODUCT MANAGEMENT ========== */

    function addProduct(
        uint256 priceWei,
        uint256 stock,
        string calldata cid,
        bytes32 metadataHash
    ) external whenNotPaused returns (uint256 id) {
        if (priceWei == 0 || stock == 0) revert InvalidArgs();
        if (bytes(cid).length == 0) revert InvalidArgs();

        id = _nextProductId.current();
        _nextProductId.increment();

        Product memory p = Product({
            id: id,
            seller: msg.sender,
            priceWei: priceWei,
            stock: stock,
            cid: cid,
            metadataHash: metadataHash,
            active: true
        });

        _products[id] = p;
        _productIds.push(id);
        _productsBySeller[msg.sender].push(id);
        _exists[id] = true;

        emit ProductAdded(id, msg.sender, priceWei, stock, cid, metadataHash);
    }

    function updateProduct(
        uint256 id,
        uint256 newPriceWei,
        bool active,
        string calldata newCid,
        bytes32 newMetadataHash
    ) external whenNotPaused {
        Product storage p = _getProductOrRevert(id);
        if (p.seller != msg.sender) revert NotSeller();
        if (newPriceWei == 0) revert InvalidArgs();

        p.priceWei = newPriceWei;
        p.active = active;

        if (bytes(newCid).length != 0) p.cid = newCid;
        if (newMetadataHash != bytes32(0)) p.metadataHash = newMetadataHash;

        emit ProductUpdated(id, p.priceWei, p.stock, p.active, p.cid, p.metadataHash);
    }

    function restock(uint256 id, uint256 additional) external whenNotPaused {
        if (additional == 0) revert InvalidArgs();
        Product storage p = _getProductOrRevert(id);
        if (p.seller != msg.sender) revert NotSeller();
        // safe to add
        unchecked {
            p.stock += additional;
        }
        if (p.stock > 0 && !p.active) {
            p.active = true;
        }
        emit ProductRestocked(id, additional);
    }

    /* ========== PURCHASE FLOW (PULL PAYMENTS) ========== */

    // buy mints an order receipt (ERC721) and credits seller + feeRecipient balances
    function buy(uint256 id, uint256 quantity, string calldata orderMetadataURI)
        external
        payable
        nonReentrant
        whenNotPaused
    {
        if (quantity == 0) revert InvalidArgs();

        Product storage p = _getProductOrRevert(id);

        if (!p.active) revert InactiveProduct();
        if (p.stock < quantity) revert OutOfStock();

        uint256 total = p.priceWei * quantity;
        if (msg.value != total) revert WrongPrice();

        // update stock
        unchecked {
            p.stock -= quantity;
        }
        if (p.stock == 0) {
            p.active = false;
        }

        uint256 fee = (feeBps == 0) ? 0 : (total * feeBps) / 10_000;
        uint256 toSeller = total - fee;

        // credit balances (pull pattern)
        balances[p.seller] += toSeller;
        if (fee > 0 && feeRecipient != address(0)) {
            balances[feeRecipient] += fee;
        } else {
            // If no feeRecipient, keep fee in contract to owner withdraw
            balances[owner()] += fee;
        }

        // mint order receipt NFT to buyer
        uint256 orderId = _nextOrderId.current();
        _nextOrderId.increment();
        _safeMint(msg.sender, orderId);
        if (bytes(orderMetadataURI).length != 0) {
            _setTokenURI(orderId, orderMetadataURI);
        }

        emit ProductPurchased(id, msg.sender, quantity, total, orderId);
    }

    // withdraw any credited balance
    function withdraw() external nonReentrant {
        uint256 amount = balances[msg.sender];
        if (amount == 0) revert InvalidArgs();
        balances[msg.sender] = 0;
        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        if (!ok) {
            // restore on failure
            balances[msg.sender] = amount;
            revert TransferFailed();
        }
        emit Withdrawal(msg.sender, amount);
    }

    /* ========== VIEWS / HELPERS ========== */

    function totalProducts() external view returns (uint256) {
        return _productIds.length;
    }

    // return array of product ids (pagination encouraged off-chain)
   // return array of product ids (pagination encouraged off-chain)
function getAllProductIds(uint256 offset, uint256 limit) external view returns (uint256[] memory ids) {
    uint256 n = _productIds.length;
    if (offset >= n) {
        return new uint256[](0); // Return an empty array
    }
    uint256 end = offset + limit;
    if (end > n) end = n;
    ids = new uint256[](end - offset);
    for (uint256 i = offset; i < end; i++) {
        ids[i - offset] = _productIds[i];
    }
}

    function getProduct(uint256 id)
        external
        view
        returns (
            uint256 productId,
            address seller,
            uint256 priceWei,
            uint256 stock,
            string memory cid,
            bytes32 metadataHash,
            bool active
        )
    {
        Product storage p = _getProductOrRevert(id);
        return (p.id, p.seller, p.priceWei, p.stock, p.cid, p.metadataHash, p.active);
    }

    function getProductsBySeller(address seller) external view returns (uint256[] memory ids) {
        return _productsBySeller[seller];
    }

    /* ========== INTERNAL HELPERS ========== */

    function _getProductOrRevert(uint256 id) internal view returns (Product storage) {
        if (!_exists[id]) revert("NO_PRODUCT");
        return _products[id];
    }

    // Minimal tokenURI support: override _baseURI + store per-token URIs if needed
    mapping(uint256 => string) private _tokenURIs;

    function _setTokenURI(uint256 tokenId, string memory _uri) internal virtual {
        require(_existsToken(tokenId), "ERC721: URI set of nonexistent token");
        _tokenURIs[tokenId] = _uri;
    }

    function _existsToken(uint256 tokenId) internal view returns (bool) {
        return _existsERC721(tokenId);
    }

    // helper to check ERC721 existence (wraps OZ _exists)
    function _existsERC721(uint256 tokenId) internal view returns (bool) {
        return _existsERC721_internal(tokenId);
    }

    // --- Because _exists is internal in OZ we expose via this helper ---
    // --- Because _exists is internal in OZ we expose via this helper ---
function _existsERC721_internal(uint256 tokenId) internal view returns (bool) {
    try this.ownerOf(tokenId) returns (address) {
        return true;
    } catch {
        return false;
    }
}

    // Override tokenURI to return stored value if set
    function tokenURI(uint256 tokenId) public view virtual override returns (string memory) {
        require(_existsERC721(tokenId), "ERC721Metadata: URI query for nonexistent token");
        string memory uri = _tokenURIs[tokenId];
        if (bytes(uri).length > 0) {
            return uri;
        }
        return super.tokenURI(tokenId);
    }

    
    /* ========== FALLBACKS ========== */
    receive() external payable {
        // allow contract to receive ETH (e.g., if owner sends)
        balances[owner()] += msg.value;
    }

    fallback() external payable {
        balances[owner()] += msg.value;
    }
}