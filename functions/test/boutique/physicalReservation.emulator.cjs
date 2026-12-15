'use strict';

const { test, after } = require('node:test');
const assert = require('node:assert/strict');
if (!['127.0.0.1:8087', '127.0.0.1:8088'].includes(process.env.FIRESTORE_EMULATOR_HOST)
    || process.env.GCLOUD_PROJECT !== 'demo-boutique-qr') {
  throw new Error('Demo emulator only');
}
const admin = require('firebase-admin');
admin.initializeApp({ projectId: 'demo-boutique-qr' });
const db = admin.firestore();
const { createBoutiqueOrderHandler } = require('../../src/boutique/createOrder');
const { executePhysicalOperation } = require('../../src/boutique/physicalOperations');
const clubId = `qa_auto_${Date.now()}`;
const club = db.collection('clubs').doc(clubId);
const dependencies = {
  db,
  assertBoutiqueAccess: async () => ({}),
  resolveClubBankSettings: async () => ({ iban: 'BE68539007547034', beneficiary: 'Club fictif' }),
  qrToDataURL: async () => 'data:image/png;base64,fictional',
  sendBoutiqueOrderEmail: async () => admin.firestore.Timestamp.now(),
};
after(async () => { await db.recursiveDelete(club); await admin.app().delete(); });

test('simultaneous orders reserve the single physical item once and backorder the other', async () => {
  await club.collection('settings').doc('feature_flags').set({ boutiqueQrEnabled: true, boutiqueMobileEnabled: true, boutiqueAccess: 'tous' });
  await club.collection('members').doc('rb').set({ member_status: 'active', displayName: 'Responsable', clubStatuten: ['RB'] });
  for (const id of ['buyer1', 'buyer2']) {
    await club.collection('members').doc(id).set({ member_status: 'active', displayName: id, email: `${id}@example.invalid` });
  }
  await club.collection('products').doc('kit').set({ name: 'Kit', category: 'brevets_formations', visibility: 'published',
    inventoryMode: 'preorder', autoReservePhysicalStock: true, supplierId: 'supplier',
    pricing: { salePrice: 40 }, variants: [{ id: 'standard', label: 'Standard' }], deliveryModes: ['pool_pickup'] });
  await club.collection('boutique_physical_stock_units').doc('piece').set({ productId: 'kit', variantId: 'standard',
    location: 'Geoffroy', destination: 'free', saleStatus: 'sale_ready', finish: 'not_required_reviewed',
    requiresEmbroidery: false, history: [] });

  const placeOrder = (id) => createBoutiqueOrderHandler({ auth: { uid: id }, data: { clubId,
    idempotencyKey: `checkout-${id}-12345678`, items: [{ productId: 'kit', variantId: 'standard', qty: 1 }] } }, dependencies);
  const [first, second] = await Promise.all([placeOrder('buyer1'), placeOrder('buyer2')]);
  const orders = await Promise.all([first, second].map((result) => club.collection('orders').doc(result.orderId).get()));
  const lines = orders.map((snapshot) => snapshot.data().items[0]);
  assert.equal(lines.filter((line) => line.physicalStockUnitIds?.includes('piece')).length, 1);
  assert.equal(lines.filter((line) => line.fulfillmentStatus === 'awaiting_restock').length, 1);
  const piece = (await club.collection('boutique_physical_stock_units').doc('piece').get()).data();
  assert.equal(piece.destination, 'customer_reserved');
  assert.equal(piece.location, 'Geoffroy');
  const retry = await placeOrder('buyer1');
  assert.equal(retry.orderId, first.orderId);
  assert.equal(retry.duplicate, true);

  const reservedOrder = orders.find((snapshot) => snapshot.data().items[0].physicalStockUnitIds?.includes('piece'));
  await reservedOrder.ref.update({ status: 'paid', 'payment.status': 'paid' });
  const actor = { uid: 'rb', clubClaim: clubId };
  const call = (action, data) => executePhysicalOperation(db, actor, { clubId, expectedActorId: 'rb', action, ...data });
  const selection = async () => {
    const { unit } = await call('lookup', { unitId: 'piece' });
    return [{ id: unit.id, revision: unit.revision }];
  };
  const dispatch = await call('dispatch', { units: await selection(), idempotencyKey: 'dispatch-physical-123456',
    sourceLocation: 'Geoffroy', destination: 'Piscine', assigneeIds: ['rb'], pickupPoint: true,
    pickupWindow: 'Vendredi 19h–21h' });
  const inTransit = (await club.collection('boutique_physical_stock_units').doc('piece').get()).data();
  assert.equal(inTransit.location, 'En transport → Piscine');
  assert.equal(inTransit.customerOrderId, reservedOrder.id);
  await call('arrive', { units: await selection(), idempotencyKey: 'arrive-physical-123456', missionId: dispatch.missionId });
  await call('deliver', { units: await selection(), idempotencyKey: 'deliver-physical-123456', missionId: dispatch.missionId,
    recipientMemberId: reservedOrder.data().buyer.userId, confirmed: true });
  const delivered = (await club.collection('boutique_physical_stock_units').doc('piece').get()).data();
  assert.equal(delivered.location, 'Piscine');
  assert.equal(delivered.saleStatus, 'sold');
  assert.equal((await reservedOrder.ref.get()).data().status, 'delivered');
});
