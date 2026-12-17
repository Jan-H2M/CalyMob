const { onDocumentUpdated } = require('firebase-functions/v2/firestore');
const { sendNewOperationPush } = require('./newOperationPush');

exports.onOperationOpened = onDocumentUpdated(
  {
    document: 'clubs/{clubId}/operations/{operationId}',
    region: 'europe-west1',
  },
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (before?.statut !== 'brouillon' || after?.statut !== 'ouvert') return null;

    return sendNewOperationPush(event, event.data.after, after);
  },
);
