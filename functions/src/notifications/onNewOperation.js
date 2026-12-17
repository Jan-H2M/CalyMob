const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { sendNewOperationPush } = require('./newOperationPush');

exports.onNewOperation = onDocumentCreated(
  {
    document: 'clubs/{clubId}/operations/{operationId}',
    region: 'europe-west1',
  },
  async (event) => {
    const operation = event.data?.data();
    if (operation?.statut !== 'ouvert') return null;

    return sendNewOperationPush(event, event.data, operation);
  },
);
