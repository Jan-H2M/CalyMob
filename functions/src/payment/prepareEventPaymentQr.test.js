jest.mock('./sendPaymentQrEmail', () => ({
  aggregatePaymentForInscription: jest.fn(),
  ensureEventNumber: jest.fn(async () => 'SAAAL'),
  generatePaymentCommunication: jest.requireActual('./sendPaymentQrEmail').generatePaymentCommunication,
  resolveInstallmentPaymentForInscription: jest.fn(),
}));
jest.mock('./eventPaymentIntent', () => ({
  prepareEventPaymentIntent: jest.fn(),
}));

const { prepareEventPaymentIntent } = require('./eventPaymentIntent');
const {
  aggregatePaymentForInscription,
  resolveInstallmentPaymentForInscription,
} = require('./sendPaymentQrEmail');
const { prepareEventPaymentRequest } = require('./prepareEventPaymentQr');

function dbWith(inscription) {
  const snapshot = (data) => ({ exists: Boolean(data), data: () => data });
  const operationRef = {
    get: async () => snapshot({ titre: 'EDM 2027 - Colera' }),
    collection: () => ({ doc: () => ({ get: async () => snapshot(inscription) }) }),
  };
  return { collection: () => ({ doc: () => ({ collection: () => ({ doc: () => operationRef }) }) }) };
}

const input = { clubId: 'calypso', operationId: 'op', participantId: 'payer', installmentId: 'a1', installmentLabel: 'Acompte 1' };

beforeEach(() => {
  jest.clearAllMocks();
  prepareEventPaymentIntent.mockImplementation(async (_db, data) => ({
    id: 'intent-1', paymentCode: 'KQTM', communication: data.communicationForCode('KQTM'),
  }));
});

test('an on-screen QR gets the same coded payment request as an emailed one', async () => {
  resolveInstallmentPaymentForInscription.mockResolvedValue({
    ownOpen: true, amountDue: 100, aggregatedDue: 200, guests: [{ inscriptionId: 'guest', name: 'Marie V', prix: 100 }],
  });
  const result = await prepareEventPaymentRequest(
    dbWith({ membre_prenom: 'Patrick', membre_nom: 'BAUFFE' }), input);

  expect(result.amount).toBe(200);
  expect(result.paymentCode).toBe('KQTM');
  expect(result.paymentIntentId).toBe('intent-1');
  expect(result.communication.startsWith('+++OP-SAAAL-KQTM+++ Patrick BAUFFE Tranche 1')).toBe(true);
  expect(prepareEventPaymentIntent.mock.calls[0][1]).toMatchObject({
    participantId: 'payer', installmentId: 'a1', amount: 200, eventNumber: 'SAAAL',
  });
  expect(aggregatePaymentForInscription).not.toHaveBeenCalled();
});

test('a flat event uses the open total of the member and guests', async () => {
  aggregatePaymentForInscription.mockResolvedValue({ totalAmount: 45, parentAmount: 15, guests: [] });
  const result = await prepareEventPaymentRequest(
    dbWith({ membre_prenom: 'Jeanne', membre_nom: 'LISON' }), { ...input, installmentId: undefined, installmentLabel: undefined });
  expect(result.amount).toBe(45);
  expect(result.communication.startsWith('+++OP-SAAAL-KQTM+++ Jeanne LISON')).toBe(true);
});

test('nothing is prepared for a canceled or fully paid registration', async () => {
  await expect(prepareEventPaymentRequest(
    dbWith({ registration_status: 'canceled' }), input)).rejects.toThrow('annulée');
  resolveInstallmentPaymentForInscription.mockResolvedValue({ aggregatedDue: 0, guests: [] });
  await expect(prepareEventPaymentRequest(
    dbWith({ membre_prenom: 'A', membre_nom: 'B' }), input)).rejects.toThrow('Aucun montant');
  expect(prepareEventPaymentIntent).not.toHaveBeenCalled();
});
