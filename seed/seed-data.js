// seed-data.js - sample data for the Helm labs.
// Run with: ./mongodb-helm.sh seed
// Safe to run more than once: every document has a fixed _id and is upserted,
// so a second run updates the same documents instead of duplicating them.

// Authenticate with the root credentials the pod already has in its
// environment (they come from the Kubernetes Secret, not from this file).
const admin = db.getSiblingDB("admin");
admin.auth(process.env.MONGO_INITDB_ROOT_USERNAME, process.env.MONGO_INITDB_ROOT_PASSWORD);

const appdb = db.getSiblingDB(process.env.MONGO_INITDB_DATABASE || "applicationdb");

const data = {
  customers: [
    { _id: "C001", name: "Ada Obi",       email: "ada.obi@example.com",       city: "Baltimore",  tier: "gold" },
    { _id: "C002", name: "Marcus Lee",    email: "marcus.lee@example.com",    city: "Atlanta",    tier: "silver" },
    { _id: "C003", name: "Priya Nair",    email: "priya.nair@example.com",    city: "Austin",     tier: "gold" },
    { _id: "C004", name: "Elena Petrova", email: "elena.petrova@example.com", city: "Chicago",    tier: "bronze" },
    { _id: "C005", name: "Samuel Okoro",  email: "samuel.okoro@example.com",  city: "Baltimore",  tier: "silver" },
  ],
  products: [
    { _id: "P100", name: "Laptop stand",        category: "accessories", price: 39.99,  stock: 120 },
    { _id: "P101", name: "Mechanical keyboard", category: "peripherals", price: 89.00,  stock: 45 },
    { _id: "P102", name: "USB-C hub",           category: "accessories", price: 54.50,  stock: 80 },
    { _id: "P103", name: "27-inch monitor",     category: "displays",    price: 279.00, stock: 18 },
    { _id: "P104", name: "Webcam",              category: "peripherals", price: 64.25,  stock: 0 },
    { _id: "P105", name: "Noise-cancelling headset", category: "audio",  price: 149.00, stock: 32 },
  ],
  orders: [
    { _id: "O9001", customerId: "C001", status: "shipped",   orderedAt: ISODate("2026-11-02T14:10:00Z"), items: [{ productId: "P101", qty: 1 }, { productId: "P102", qty: 2 }], total: 198.00 },
    { _id: "O9002", customerId: "C002", status: "shipped",   orderedAt: ISODate("2026-11-05T09:30:00Z"), items: [{ productId: "P100", qty: 1 }], total: 39.99 },
    { _id: "O9003", customerId: "C003", status: "pending",   orderedAt: ISODate("2026-11-12T17:45:00Z"), items: [{ productId: "P103", qty: 1 }, { productId: "P105", qty: 1 }], total: 428.00 },
    { _id: "O9004", customerId: "C001", status: "delivered", orderedAt: ISODate("2026-11-15T11:05:00Z"), items: [{ productId: "P105", qty: 1 }], total: 149.00 },
    { _id: "O9005", customerId: "C004", status: "cancelled", orderedAt: ISODate("2026-11-18T08:20:00Z"), items: [{ productId: "P104", qty: 1 }], total: 64.25 },
    { _id: "O9006", customerId: "C005", status: "pending",   orderedAt: ISODate("2026-11-21T20:15:00Z"), items: [{ productId: "P100", qty: 2 }, { productId: "P102", qty: 1 }], total: 134.48 },
    { _id: "O9007", customerId: "C003", status: "shipped",   orderedAt: ISODate("2026-11-24T13:00:00Z"), items: [{ productId: "P101", qty: 2 }], total: 178.00 },
    { _id: "O9008", customerId: "C002", status: "delivered", orderedAt: ISODate("2026-11-26T10:40:00Z"), items: [{ productId: "P103", qty: 1 }], total: 279.00 },
  ],
};

for (const [name, docs] of Object.entries(data)) {
  appdb.getCollection(name).bulkWrite(
    docs.map((doc) => ({ replaceOne: { filter: { _id: doc._id }, replacement: doc, upsert: true } }))
  );
}

appdb.customers.createIndex({ email: 1 }, { unique: true });
appdb.orders.createIndex({ customerId: 1, orderedAt: -1 });

print("Seeded database: " + appdb.getName());
for (const name of Object.keys(data)) {
  print("  " + name + ": " + appdb.getCollection(name).countDocuments() + " documents");
}
