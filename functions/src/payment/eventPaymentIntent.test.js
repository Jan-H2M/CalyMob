const {
  allocationSignature,
  buildInstallmentAllocations,
  buildIntentId,
  generatePaymentCode,
  normalizePaymentCommunication,
  PAYMENT_CODE_ALPHABET,
  paymentReferenceKey,
  prepareEventPaymentIntent,
} = require('./eventPaymentIntent');
const { generatePaymentCommunication } = require('./sendPaymentQrEmail');

describe('eventPaymentIntent', () => {
  test('snapshots a member and all open guests without folding amounts into the member', () => {
    const allocations = buildInstallmentAllocations({
      participantId: 'samuel',
      memberFirstName: 'Samuel',
      memberLastName: 'DURT',
      installmentPayment: {
        ownOpen: true,
        amountDue: 500,
        guests: [
          { inscriptionId: 'clara', name: 'clara mathues', prix: 250 },
          { inscriptionId: 'rose', name: 'rose durt', prix: 250 },
          { inscriptionId: 'remy', name: 'remy durt', prix: 250 },
        ],
      },
    });

    expect(allocations).toEqual([
      { inscription_id: 'samuel', person_name: 'Samuel DURT', amount_cents: 50000, role: 'member' },
      { inscription_id: 'clara', person_name: 'clara mathues', amount_cents: 25000, role: 'guest' },
      { inscription_id: 'rose', person_name: 'rose durt', amount_cents: 25000, role: 'guest' },
      { inscription_id: 'remy', person_name: 'remy durt', amount_cents: 25000, role: 'guest' },
    ]);
  });

  test('creates a guest-only intent when the member installment is already paid', () => {
    expect(buildInstallmentAllocations({
      participantId: 'patrick',
      memberFirstName: 'Patrick',
      memberLastName: 'BAUFFE',
      installmentPayment: {
        ownOpen: false,
        amountDue: 0,
        guests: [{ inscriptionId: 'marie', name: 'Marie vandeputte', prix: 250 }],
      },
    })).toEqual([
      { inscription_id: 'marie', person_name: 'Marie vandeputte', amount_cents: 25000, role: 'guest' },
    ]);
  });

  test('normalizes bank variants of the same communication', () => {
    expect(normalizePaymentCommunication('+++OP-300006+++ Gozo ÉDM  Tranche 2 Samuel DURT'))
      .toBe(normalizePaymentCommunication(' OP-300006 / Gozo EDM tranche 2 Samuel Durt '));
  });

  test('intent ids are stable regardless of allocation order', () => {
    const a = [
      { inscription_id: 'member', amount_cents: 50000 },
      { inscription_id: 'guest', amount_cents: 25000 },
    ];
    const b = [...a].reverse();
    expect(allocationSignature(a)).toBe(allocationSignature(b));
    expect(buildIntentId('op', 'payer', 'inst', a)).toBe(buildIntentId('op', 'payer', 'inst', b));
  });

  describe('payment code', () => {
    function fakeDb({ existing = null, takenCodes = [] } = {}) {
      const writes = [];
      const ref = { id: 'intent' };
      const query = (filters = {}) => ({
        where: (field, _op, value) => query({ ...filters, [field]: value }),
        limit: () => ({ kind: 'query', filters }),
      });
      const collection = { doc: () => ref, ...query() };
      const db = {
        collection: () => ({ doc: () => ({ collection: () => collection }) }),
        runTransaction: async (handler) => handler({
          get: async (target) => (target.kind === 'query'
            ? { empty: !takenCodes.includes(target.filters.payment_code) }
            : { exists: Boolean(existing), get: (field) => existing?.[field] }),
          set: (_ref, value) => writes.push(value),
        }),
      };
      return { db, writes };
    }
    const input = {
      clubId: 'calypso', operationId: 'op', participantId: 'payer', eventNumber: 'SAAAL',
      installmentId: 'a1', installmentLabel: 'Acompte 1', amount: 200,
      memberFirstName: 'Patrick', memberLastName: 'BAUFFE',
      installmentPayment: { ownOpen: true, amountDue: 100, guests: [{ inscriptionId: 'guest', name: 'Marie V', prix: 100 }] },
      communication: 'legacy',
      communicationForCode: (code) => generatePaymentCommunication(
        'SAAAL', 'op', 'EDM 2027 - Colera', null, 'Patrick', 'BAUFFE', 'Acompte 1', code),
    };

    test('uses only consonants and four letters', () => {
      for (let index = 0; index < 200; index += 1) {
        expect(generatePaymentCode()).toMatch(/^[BCDFGHJKLMNPQRSTVWXZ]{4}$/);
      }
      expect(PAYMENT_CODE_ALPHABET).not.toMatch(/[AEIOUY]/);
      expect(paymentReferenceKey('SAAAL', 'KQTM')).toBe('OP-SAAAL-KQTM');
    });

    test('the reference with code fits in the 30 characters every bank passes on', () => {
      const communication = input.communicationForCode('KQTM');
      expect(communication.startsWith('+++OP-SAAAL-KQTM+++ Patrick BAUFFE Tranche 1')).toBe(true);
      expect('+++OP-SAAAL-KQTM+++'.length).toBeLessThanOrEqual(30);
      expect('+++OP-300006-KQTM+++'.length).toBeLessThanOrEqual(30);
      expect(communication.length).toBeLessThanOrEqual(140);
    });

    test('stores a free code and puts it in the communication', async () => {
      const codes = ['BBBB', 'KQTM'];
      const { db, writes } = fakeDb({ takenCodes: ['BBBB'] });
      let call = 0;
      const randomInt = () => {
        const code = codes[Math.min(Math.floor(call / 4), codes.length - 1)];
        const index = PAYMENT_CODE_ALPHABET.indexOf(code[call % 4]);
        call += 1;
        return index;
      };
      const intent = await prepareEventPaymentIntent(db, { ...input, randomInt });
      expect(intent.paymentCode).toBe('KQTM');
      expect(writes[0].payment_code).toBe('KQTM');
      expect(writes[0].payment_reference).toBe('OP-SAAAL-KQTM');
      expect(writes[0].communication.startsWith('+++OP-SAAAL-KQTM+++ ')).toBe(true);
      expect(intent.communication).toBe(writes[0].communication);
    });

    test('a card that is sent again keeps its code', async () => {
      const { db, writes } = fakeDb({ existing: { status: 'issued', payment_code: 'DFGH' } });
      const intent = await prepareEventPaymentIntent(db, input);
      expect(intent.paymentCode).toBe('DFGH');
      expect(writes[0].communication.startsWith('+++OP-SAAAL-DFGH+++ ')).toBe(true);
    });

    test('without a valid event number the legacy communication is kept', async () => {
      const { db, writes } = fakeDb();
      const intent = await prepareEventPaymentIntent(db, { ...input, eventNumber: null });
      expect(intent.paymentCode).toBeNull();
      expect(writes[0].communication).toBe('legacy');
      expect(writes[0].payment_reference).toBeNull();
    });
  });
});
