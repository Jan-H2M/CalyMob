const {
  buildBoutiqueOrderTemplateData,
  createBoutiqueOrderHandler,
} = require('./createOrder');
const { cancelBoutiqueOrderHandler } = require('./cancelOrder');

function clone(value) {
  if (Array.isArray(value)) return value.map(clone);
  if (!value || typeof value !== 'object') return value;
  if (Object.getPrototypeOf(value) !== Object.prototype) return value;
  return Object.fromEntries(Object.entries(value).map(([key, item]) => [key, clone(item)]));
}

function field(value, path) {
  return path.split('.').reduce((current, key) => current && current[key], value);
}

class Snapshot {
  constructor(reference, value) {
    this.ref = reference;
    this.id = reference.id;
    this.exists = value !== undefined;
    this.value = value;
  }

  data() { return clone(this.value); }
  get(path) { return field(this.value, path); }
}

class QuerySnapshot {
  constructor(docs) {
    this.docs = docs;
    this.empty = docs.length === 0;
  }
}

class DocumentReference {
  constructor(store, path) {
    this.firestore = store;
    this.store = store;
    this.path = path;
    this.id = path.split('/').at(-1);
  }

  collection(name) { return new CollectionReference(this.store, `${this.path}/${name}`); }
  async get() { return new Snapshot(this, this.store.docs.get(this.path)); }
  async update(value) { this.store.applyUpdate(this.path, value); }
}

class CollectionReference {
  constructor(store, path, filters = [], limitValue = null) {
    this.firestore = store;
    this.store = store;
    this.path = path;
    this.filters = filters;
    this.limitValue = limitValue;
  }

  doc(id) {
    const documentId = id || `auto-${++this.store.autoId}`;
    return new DocumentReference(this.store, `${this.path}/${documentId}`);
  }

  where(path, operator, value) {
    return new CollectionReference(this.store, this.path, [...this.filters, { path, operator, value }], this.limitValue);
  }

  limit(value) { return new CollectionReference(this.store, this.path, this.filters, value); }
}

class MemoryFirestore {
  constructor(seed) {
    this.docs = new Map(Object.entries(seed).map(([path, value]) => [path, clone(value)]));
    this.autoId = 0;
  }

  collection(name) { return new CollectionReference(this, name); }

  querySnapshot(query) {
    const prefix = `${query.path}/`;
    let docs = [...this.docs.entries()]
      .filter(([path]) => path.startsWith(prefix) && !path.slice(prefix.length).includes('/'))
      .map(([path, value]) => new Snapshot(new DocumentReference(this, path), value));
    for (const filter of query.filters) {
      docs = docs.filter((doc) => {
        const actual = doc.get(filter.path);
        if (filter.operator === '==') return actual === filter.value;
        if (filter.operator === '>=') return actual >= filter.value;
        if (filter.operator === '<=') return actual <= filter.value;
        throw new Error(`unsupported operator ${filter.operator}`);
      });
    }
    if (query.limitValue !== null) docs = docs.slice(0, query.limitValue);
    return new QuerySnapshot(docs);
  }

  applyUpdate(path, patch) {
    const current = clone(this.docs.get(path) || {});
    for (const [key, value] of Object.entries(patch)) {
      const parts = key.split('.');
      let target = current;
      while (parts.length > 1) {
        const part = parts.shift();
        target[part] = target[part] || {};
        target = target[part];
      }
      target[parts[0]] = clone(value);
    }
    this.docs.set(path, current);
  }

  async runTransaction(callback) {
    const writes = [];
    const transaction = {
      get: async (reference) => reference instanceof CollectionReference
        ? this.querySnapshot(reference)
        : new Snapshot(reference, this.docs.get(reference.path)),
      set: (reference, value, options) => writes.push({ type: 'set', reference, value, options }),
      update: (reference, value) => writes.push({ type: 'update', reference, value }),
    };
    const result = await callback(transaction);
    for (const write of writes) {
      if (write.type === 'update') {
        this.applyUpdate(write.reference.path, write.value);
      } else if (write.options?.merge) {
        this.docs.set(write.reference.path, { ...clone(this.docs.get(write.reference.path) || {}), ...clone(write.value) });
      } else {
        this.docs.set(write.reference.path, clone(write.value));
      }
    }
    return result;
  }
}

const clubId = 'calypso';
const uid = 'member-1';
const productPath = `clubs/${clubId}/products/product-1`;
const memberPath = `clubs/${clubId}/members/${uid}`;
const flagsPath = `clubs/${clubId}/settings/feature_flags`;
const now = { toMillis: () => Date.parse('2026-10-04T12:00:00.000Z'), toDate: () => new Date('2026-10-04T12:00:00.000Z') };

function product(visibility = 'published') {
  return {
    visibility,
    name: 'Polo',
    category: 'textile',
    inventoryMode: 'tracked',
    supplierId: 'supplier-1',
    deliveryModes: ['pool_pickup'],
    pricing: { salePrice: 25 },
    variants: [{
      id: 'size-m',
      label: 'M',
      attributes: { color: 'Bleu marine', gender: 'Femme' },
      stockCount: 5,
    }],
  };
}

function seed(visibility = 'published') {
  return {
    [productPath]: product(visibility),
    [memberPath]: {
      member_status: 'active',
      email: 'canonical@example.test',
      prenom: 'Ada',
      nom: 'Member',
      phoneNumber: '+32470000000',
    },
    [flagsPath]: {
      boutiqueEnabled: true,
      boutiqueMobileEnabled: true,
      boutiqueAccess: 'tous',
    },
  };
}

function request(overrides = {}) {
  return {
    auth: { uid },
    data: {
      clubId,
      buyer: {
        email: 'attacker@example.test',
        displayName: 'Attacker',
        memberId: 'someone-else',
      },
      deferPaymentEmail: true,
      idempotencyKey: 'checkout-1234567890',
      items: [{ productId: 'product-1', variantId: 'size-m', qty: 2 }],
      ...overrides,
    },
  };
}

function run(db, input = request(), overrides = {}) {
  return createBoutiqueOrderHandler(input, {
    db,
    timestampNow: () => now,
    timestampFromMillis: (value) => ({ toMillis: () => value, toDate: () => new Date(value) }),
    serverTimestamp: () => ({ serverTimestamp: true }),
    randomUUID: () => 'line-uuid',
    qrToDataURL: async () => 'data:image/png;base64,qr',
    sendBoutiqueOrderEmail: jest.fn(async () => now),
    resolveClubBankSettings: async () => ({ iban: 'BE68539007547034', beneficiary: 'Calypso' }),
    assertBoutiqueAccess: async () => ({
      memberId: uid,
      member: {
        email: 'canonical@example.test',
        prenom: 'Ada',
        nom: 'Member',
        phoneNumber: '+32470000000',
      },
    }),
    ...overrides,
  });
}

describe('createBoutiqueOrder callable transaction', () => {
  test('MOB-052 persists only canonical embroidery text colours in both order snapshots and email data', async () => {
    const data = seed();
    data[productPath].embroidery = {
      enabled: true, technique: 'embroidery', baseType: 'polo',
      name: { enabled: true, zones: ['back'], surcharge: 0, pricePerCharacter: 0, color: 'Rouge', allowedColors: ['Rouge', 'Bleu'] },
      certification: { enabled: true, zones: ['sleeve_left'], surcharge: 0, allowedValues: ['P2'], color: 'Blanc' },
    };
    const db = new MemoryFirestore(data);
    const result = await run(db, request({items: [{productId:'product-1',variantId:'size-m',qty:2,
      customizations: {name:{text:'FICTIF',zone:'back',color:'bleu'},certification:{value:'P2',zone:'sleeve_left'}}}]}));
    const order = [...db.docs.entries()].find(([path]) => /\/orders\//.test(path))[1];
    const item = order.items[0];
    expect(result.total).toBe(50);
    expect(item.customizations.name.color).toBe('Bleu');
    expect(item.customizations.certification.color).toBe('Blanc');
    expect(item.productSnapshot.customizations).toEqual(item.customizations);
    expect(item.productSnapshot.variantAttributes).toEqual({color:'Bleu marine',gender:'Femme'});
    expect(db.docs.get(productPath).variants[0]).toEqual({...data[productPath].variants[0],stockCount:3});
    expect(db.docs.get(productPath).embroidery).toEqual(data[productPath].embroidery);
    const template = buildBoutiqueOrderTemplateData(order, {clubName:'Club FICTIF',logoUrl:''});
    expect(template.items[0].name).toContain('nom « FICTIF » (back) — couleur : Bleu');
    expect(template.items[0].name).toContain('brevet P2 (sleeve_left) — couleur : Blanc');
    expect(template.items[0].name).toContain('Bleu marine');
  });

  test('reserves ready physical pieces and backorders only the remainder', async () => {
    const state = seed();
    state[productPath].inventoryMode = 'preorder';
    state[productPath].autoReservePhysicalStock = true;
    state[productPath].variants[0].stockCount = 0;
    const units = `clubs/${clubId}/boutique_physical_stock_units`;
    state[`${units}/ready`] = {
      productId: 'product-1', variantId: 'size-m', destination: 'free', saleStatus: 'sale_ready',
      finish: 'not_required_reviewed', requiresEmbroidery: false, location: 'Geoffroy', history: [],
    };
    state[`${units}/transport`] = { ...state[`${units}/ready`], transportMissionId: 'mission-1' };
    const db = new MemoryFirestore(state);
    await run(db);
    const order = [...db.docs.entries()].find(([path]) => /\/orders\//.test(path))[1];
    expect(order.items[0].physicalStockUnitIds).toEqual(['ready']);
    expect(order.items[0].fulfillmentStatus).toBe('awaiting_restock');
    expect(order.items[0].productSnapshot.reservedQty).toBe(0);
    expect(db.docs.get(`${units}/ready`)).toMatchObject({ destination: 'customer_reserved', location: 'Geoffroy' });
    expect(db.docs.get(`${units}/transport`).destination).toBe('free');
    expect(db.docs.get(productPath).variants[0].stockCount).toBe(0);
  });

  test('a second line cannot reserve the same physical piece', async () => {
    const state = seed();
    state[productPath].inventoryMode = 'preorder';
    state[productPath].autoReservePhysicalStock = true;
    const path = `clubs/${clubId}/boutique_physical_stock_units/ready`;
    state[path] = { productId: 'product-1', variantId: 'size-m', destination: 'free', saleStatus: 'sale_ready',
      finish: 'not_required_reviewed', requiresEmbroidery: false, location: 'Geoffroy', history: [] };
    const db = new MemoryFirestore(state);
    let counter = 0;
    await run(db, request({ items: [
      { productId: 'product-1', variantId: 'size-m', qty: 1 },
      { productId: 'product-1', variantId: 'size-m', qty: 1 },
    ] }), { randomUUID: () => `line-${++counter}` });
    const order = [...db.docs.entries()].find(([key]) => /\/orders\//.test(key))[1];
    expect(order.items[0].physicalStockUnitIds).toEqual(['ready']);
    expect(order.items[1].physicalStockUnitIds).toBeUndefined();
    expect(order.items[1].fulfillmentStatus).toBe('awaiting_restock');
  });

  test('preorders without the physical stock option keep their existing behavior', async () => {
    const state = seed();
    state[productPath].inventoryMode = 'preorder';
    const db = new MemoryFirestore(state);
    await run(db);
    const order = [...db.docs.entries()].find(([path]) => /\/orders\//.test(path))[1];
    expect(order.items[0].physicalStockUnitIds).toBeUndefined();
    expect(order.items[0].fulfillmentStatus).toBe('awaiting_restock');
  });

  test('digital delivery does not reserve a physical piece', async () => {
    const state = seed();
    state[productPath].inventoryMode = 'preorder';
    state[productPath].autoReservePhysicalStock = true;
    state[productPath].deliveryModes = ['digital', 'pool_pickup'];
    const path = `clubs/${clubId}/boutique_physical_stock_units/ready`;
    state[path] = { productId: 'product-1', variantId: 'size-m', destination: 'free', saleStatus: 'sale_ready',
      finish: 'not_required_reviewed', requiresEmbroidery: false, location: 'Geoffroy', history: [] };
    const db = new MemoryFirestore(state);
    await run(db, request({ items: [{ productId: 'product-1', variantId: 'size-m', qty: 1, deliveryMode: 'digital' }] }));
    const order = [...db.docs.entries()].find(([key]) => /\/orders\//.test(key))[1];
    expect(order.items[0].physicalStockUnitIds).toBeUndefined();
    expect(db.docs.get(path).destination).toBe('free');
  });

  test('unsupported physical piece identifiers remain available for manual review', async () => {
    const state = seed();
    state[productPath].inventoryMode = 'preorder';
    state[productPath].autoReservePhysicalStock = true;
    const path = `clubs/${clubId}/boutique_physical_stock_units/${'x'.repeat(150)}`;
    state[path] = { productId: 'product-1', variantId: 'size-m', destination: 'free', saleStatus: 'sale_ready',
      finish: 'not_required_reviewed', requiresEmbroidery: false, location: 'Geoffroy', history: [] };
    const db = new MemoryFirestore(state);
    await run(db, request({ items: [{ productId: 'product-1', variantId: 'size-m', qty: 1 }] }));
    const order = [...db.docs.entries()].find(([key]) => /\/orders\//.test(key))[1];
    expect(order.items[0].physicalStockUnitIds).toBeUndefined();
    expect(order.items[0].fulfillmentStatus).toBe('awaiting_restock');
    expect(db.docs.get(path).destination).toBe('free');
  });

  test.each([false, true])('cancellation handles a reserved piece with transport active = %s', async (transportActive) => {
    const state = seed();
    state[productPath].inventoryMode = 'preorder';
    state[productPath].autoReservePhysicalStock = true;
    const path = `clubs/${clubId}/boutique_physical_stock_units/ready`;
    state[path] = { productId: 'product-1', variantId: 'size-m', destination: 'free', saleStatus: 'sale_ready',
      finish: 'not_required_reviewed', requiresEmbroidery: false, location: 'Geoffroy', history: [] };
    const db = new MemoryFirestore(state);
    const result = await run(db, request({ items: [{ productId: 'product-1', variantId: 'size-m', qty: 1 }] }));
    if (transportActive) db.applyUpdate(path, { transportMissionId: 'mission-1' });
    const cancellation = cancelBoutiqueOrderHandler(
      { auth: { uid }, data: { clubId, orderId: result.orderId } },
      { db, assertAccess: async () => ({}) },
    );
    if (transportActive) {
      await expect(cancellation).rejects.toMatchObject({ code: 'failed-precondition' });
      expect(db.docs.get(path).destination).toBe('customer_reserved');
      expect(db.docs.get(`clubs/${clubId}/orders/${result.orderId}`).status).toBe('awaiting_payment');
    } else {
      await expect(cancellation).resolves.toEqual({ success: true });
      expect(db.docs.get(path)).toMatchObject({ destination: 'free', location: 'Geoffroy', customerOrderId: null });
      expect(db.docs.get(`clubs/${clubId}/orders/${result.orderId}`).status).toBe('cancelled');
    }
  });
  test('MOB-052 persists canonical colour in both immutable order snapshots and payment description', async () => {
    const state=seed();
    state[productPath].embroidery={enabled:true,technique:'embroidery',name:{enabled:true,zones:['back'],pricingMode:'fixed',fixedPrice:4,color:'Rouge',allowedColors:['Rouge','Bleu']}};
    const db=new MemoryFirestore(state);
    await run(db,request({items:[{productId:'product-1',variantId:'size-m',qty:1,customizations:{name:{text:'FICTIF',zone:'back',color:'Bleu'}}}]}));
    const saved=[...db.docs.entries()].find(([path])=>/\/orders\//.test(path))[1];
    expect(saved.items[0].customizations.name.color).toBe('Bleu');
    expect(saved.items[0].productSnapshot.customizations.name.color).toBe('Bleu');
    expect(saved.items[0].unitPrice).toBe(29);
    const description=buildBoutiqueOrderTemplateData(saved,{clubName:'Club FICTIF',logoUrl:''});
    expect(description.items[0].name).toContain('couleur : Bleu');
  });

  test('MOB-052 rejects stale text colour before any order, payment or inventory writes', async () => {
    const data = seed();
    data[productPath].embroidery = {enabled:true, name:{enabled:true,zones:['back'],color:'Blanc'}};
    const db = new MemoryFirestore(data);
    const before = clone([...db.docs]);
    await expect(run(db, request({items:[{productId:'product-1',variantId:'size-m',qty:1,
      customizations:{name:{text:'FICTIF',zone:'back',color:'Rouge'}}}]})))
      .rejects.toMatchObject({code:'invalid-argument',details:{customization:'name.color'}});
    expect(clone([...db.docs])).toEqual(before);
  });

  test('uses the immutable product snapshot name in payment emails', () => {
    const templateData = buildBoutiqueOrderTemplateData({
      orderNumber: 'BTQ-2026-0039',
      buyer: { displayName: 'Jan ANDRIESSENS', email: 'canonical@example.test' },
      payment: { amount: 20, communication: '+++BTQ-2026-0039+++' },
      items: [{
        productId: 'Vb3iVyPXR8IA8JTVNS9Q',
        qty: 1,
        deliveryMode: 'pool_pickup',
        productSnapshot: {
          name: 'Softshell Calypso',
          variantLabel: 'M',
          variantAttributes: { color: 'Bleu marine', gender: 'Femme' },
          customizations: {
            technique: 'embroidery',
            clubLogo: { enabled: true, zone: 'coeur' },
            name: { text: 'Jan', zone: 'manche droite' },
            certification: { value: 'P3', zone: 'manche gauche' },
          },
        },
      }],
    }, { clubName: 'Calypso Diving Club', logoUrl: '' });

    expect(templateData.items).toEqual([
      {
        name: 'Softshell Calypso · M · Bleu marine · Femme · Broderie: logo club (coeur), nom « Jan » (manche droite), brevet P3 (manche gauche) · Retrait piscine',
        quantity: 1,
      },
    ]);
    expect(templateData.qrCodeImage).toBe('cid:qrcode');
    expect(JSON.stringify(templateData)).not.toContain('Vb3iVyPXR8IA8JTVNS9Q');
  });

  test('does not duplicate attributes already present in a composite variant label', () => {
    const templateData = buildBoutiqueOrderTemplateData({
      orderNumber: 'BTQ-2026-0041',
      buyer: { displayName: 'Jan ANDRIESSENS' },
      payment: { amount: 67 },
      items: [{
        qty: 1,
        productSnapshot: {
          name: 'Softshell Calypso',
          variantLabel: 'M · Bleu marine · Femme',
          variantAttributes: { color: 'Bleu marine', gender: 'Femme' },
        },
      }],
    }, { clubName: 'Calypso Diving Club', logoUrl: '' });

    expect(templateData.items[0].name).toBe('Softshell Calypso · M · Bleu marine · Femme');
  });

  test('keeps short attributes that merely occur inside another word', () => {
    const templateData = buildBoutiqueOrderTemplateData({
      orderNumber: 'BTQ-2026-0042',
      buyer: { displayName: 'Jan ANDRIESSENS' },
      payment: { amount: 67 },
      items: [{
        qty: 1,
        productSnapshot: {
          name: 'Softshell Calypso',
          variantLabel: 'Bleu marine',
          variantAttributes: { size: 'M', gender: 'Femme' },
        },
      }],
    }, { clubName: 'Calypso Diving Club', logoUrl: '' });

    expect(templateData.items[0].name).toBe('Softshell Calypso · Bleu marine · M · Femme');
  });

  test.each(['draft', 'archived', null])('rejects visibility %p without writes', async (visibility) => {
    const db = new MemoryFirestore(seed(visibility));
    const before = clone([...db.docs]);
    await expect(run(db)).rejects.toMatchObject({
      code: 'failed-precondition',
      details: { code: 'PRODUCT_NOT_PUBLISHED' },
    });
    expect(clone([...db.docs])).toEqual(before);
  });

  test('snapshots variant attributes for complete immutable order details', async () => {
    const db = new MemoryFirestore(seed());
    await run(db);
    const order = [...db.docs.entries()].find(([path]) => /\/orders\//.test(path))[1];

    expect(order.items[0].productSnapshot).toMatchObject({
      variantLabel: 'M',
      variantAttributes: { color: 'Bleu marine', gender: 'Femme' },
    });
  });

  test('commits canonical buyer identity, inventory reservation and payment snapshot atomically', async () => {
    const db = new MemoryFirestore(seed());
    const result = await run(db);
    expect(result).toMatchObject({ success: true, total: 50 });
    expect(result).not.toHaveProperty('duplicate');

    const orders = [...db.docs.entries()].filter(([path]) => /\/orders\//.test(path));
    expect(orders).toHaveLength(1);
    expect(orders[0][1]).toMatchObject({
      buyer: {
        userId: uid,
        memberId: uid,
        displayName: 'Ada Member',
        email: 'canonical@example.test',
        phone: '+32470000000',
      },
      pricing: { total: 50 },
      status: 'awaiting_payment',
      idempotencyKey: 'checkout-1234567890',
    });
    expect(db.docs.get(productPath).variants[0].stockCount).toBe(3);
    expect([...db.docs.keys()].filter((path) => /\/inventoryMutations\//.test(path))).toHaveLength(1);
  });

  test('replays the same buyer idempotency key without a second order or stock reservation', async () => {
    const db = new MemoryFirestore(seed());
    const first = await run(db);
    const second = await run(db);
    expect(second).toMatchObject({ success: true, duplicate: true, orderId: first.orderId });
    expect([...db.docs.keys()].filter((path) => /\/orders\//.test(path))).toHaveLength(1);
    expect([...db.docs.keys()].filter((path) => /\/inventoryMutations\//.test(path))).toHaveLength(1);
    expect(db.docs.get(productPath).variants[0].stockCount).toBe(3);
  });

  test('denies a replay when transactional membership is no longer authorized', async () => {
    const db = new MemoryFirestore(seed());
    await run(db);
    db.docs.set(memberPath, { ...db.docs.get(memberPath), member_status: 'inactive' });

    await expect(run(db)).rejects.toMatchObject({ code: 'permission-denied' });
    expect([...db.docs.keys()].filter((path) => /\/orders\//.test(path))).toHaveLength(1);
    expect(db.docs.get(productPath).variants[0].stockCount).toBe(3);
  });

  test('revalidates tester responsibility and feature flags inside the transaction', async () => {
    const scenarios = [
      {
        member: { ...seed()[memberPath], clubStatuten: [] },
        flags: { boutiqueEnabled: true, boutiqueAccess: 'testeurs' },
      },
      {
        member: { ...seed()[memberPath], clubStatuten: ['Responsable boutique'] },
        flags: { boutiqueEnabled: false, boutiqueMobileEnabled: false, boutiqueAccess: 'testeurs' },
      },
    ];

    for (const scenario of scenarios) {
      const data = seed();
      data[memberPath] = scenario.member;
      data[flagsPath] = scenario.flags;
      const db = new MemoryFirestore(data);
      const before = clone([...db.docs]);
      await expect(run(db)).rejects.toMatchObject({ code: 'permission-denied' });
      expect(clone([...db.docs])).toEqual(before);
    }
  });

  test('rolls back every write when stock is insufficient', async () => {
    const data = seed();
    data[productPath].variants[0].stockCount = 1;
    const db = new MemoryFirestore(data);
    const before = clone([...db.docs]);
    await expect(run(db)).rejects.toMatchObject({
      code: 'failed-precondition',
      details: { code: 'OUT_OF_STOCK', available: 1, requested: 2 },
    });
    expect(clone([...db.docs])).toEqual(before);
  });

  test('sends the payment email only after the order transaction commits', async () => {
    const db = new MemoryFirestore(seed());
    const sentAt = { toDate: () => new Date('2026-10-04T12:00:01.000Z') };
    const sendBoutiqueOrderEmail = jest.fn(async ({ orderRef, order }) => {
      expect(db.docs.has(orderRef.path)).toBe(true);
      expect(order).toMatchObject({ buyer: { email: 'canonical@example.test' } });
      return sentAt;
    });

    const result = await run(db, request({ deferPaymentEmail: false }), { sendBoutiqueOrderEmail });

    expect(sendBoutiqueOrderEmail).toHaveBeenCalledTimes(1);
    expect(result.payment).toMatchObject({
      emailStatus: 'sent',
      emailSentAt: '2026-10-04T12:00:01.000Z',
    });
  });

  test.each(['bank', 'email'])('new %s choice is saved and emailed even with the old defer flag', async (paymentPresentation) => {
    const db = new MemoryFirestore(seed());
    const send = jest.fn(async () => now);
    const input = request({ paymentPresentation, deferPaymentEmail: true });
    const result = await run(db, input, { sendBoutiqueOrderEmail: send });
    const order = db.docs.get(`clubs/${clubId}/orders/${result.orderId}`);
    expect(order.payment.presentation).toBe(paymentPresentation);
    expect(result.payment).toMatchObject({ presentation: paymentPresentation, emailStatus: 'sent' });
    expect(send).toHaveBeenCalledTimes(1);
    // A replay keeps the original presentation and never sends a second mail.
    const replay = await run(db, request({ paymentPresentation: paymentPresentation === 'bank' ? 'email' : 'bank' }), { sendBoutiqueOrderEmail: send });
    expect(replay.orderId).toBe(result.orderId);
    expect(replay.payment.presentation).toBe(paymentPresentation);
    expect(send).toHaveBeenCalledTimes(1);
  });
  test('legacy clients get a payment mail without inventing their presentation choice', async () => {
    const send = jest.fn(async () => now);
    const result = await run(new MemoryFirestore(seed()), request(), { sendBoutiqueOrderEmail: send });
    expect(result.payment.presentation).toBe('unspecified');
    expect(send).toHaveBeenCalledTimes(1);
  });
  test('mail failure preserves the saved payable order and does not send again on a checkout retry', async () => {
    const db = new MemoryFirestore(seed());
    const send = jest.fn(async () => { throw new Error('synthetic provider failure'); });
    const result = await run(db, request({ paymentPresentation: 'bank' }), { sendBoutiqueOrderEmail: send });
    expect(result.success).toBe(true);
    expect(result.payment.emailStatus).toBe('failed');
    expect(db.docs.get(`clubs/${clubId}/orders/${result.orderId}`).payment.email_status).toBe('failed');
    await run(db, request(), { sendBoutiqueOrderEmail: send });
    expect(send).toHaveBeenCalledTimes(1);
  });
  test('invalid presentation makes no order, reservation or mail', async () => {
    const db = new MemoryFirestore(seed());
    const before = clone([...db.docs]);
    await expect(run(db, request({ paymentPresentation: 'arbitrary' }))).rejects.toMatchObject({ code: 'invalid-argument' });
    expect(clone([...db.docs])).toEqual(before);
  });
});
