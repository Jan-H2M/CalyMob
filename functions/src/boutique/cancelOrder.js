const { onCall, HttpsError } = require('firebase-functions/v2/https');
const admin = require('firebase-admin');
const {
  REGION,
  assertBoutiqueAccess,
  buildDomainError,
  getClubRef,
  mapErrorToHttps,
} = require('./shared');

async function cancelBoutiqueOrderHandler(request, dependencies = {}) {
    if (!request.auth || !request.auth.uid) {
      throw new HttpsError('unauthenticated', 'Authentification requise');
    }

    const clubId = typeof request.data?.clubId === 'string' ? request.data.clubId.trim() : '';
    const orderId = typeof request.data?.orderId === 'string' ? request.data.orderId.trim() : '';
    if (!clubId || !orderId) {
      throw new HttpsError('invalid-argument', 'clubId ou orderId manquant');
    }

    const db = dependencies.db || admin.firestore();
    const clubRef = getClubRef(db, clubId);
    await (dependencies.assertAccess || assertBoutiqueAccess)({ clubRef, authUid: request.auth.uid, HttpsError });

    const orderRef = clubRef.collection('orders').doc(orderId);
    const inventoryMutationsRef = clubRef.collection('inventoryMutations');

    try {
      await db.runTransaction(async (transaction) => {
        const orderSnap = await transaction.get(orderRef);
        if (!orderSnap.exists) {
          throw buildDomainError('ORDER_NOT_FOUND', 'Commande introuvable', { orderId });
        }

        const order = orderSnap.data() || {};
        if (order.buyer?.userId !== request.auth.uid) {
          throw new HttpsError('permission-denied', 'Cette commande ne vous appartient pas');
        }
        if (order.paymentPlan) {
          throw buildDomainError('ORDER_NOT_CANCELLABLE', 'Une commande modifiée avec virements en cours doit être vérifiée par le responsable Boutique avant annulation.');
        }
        if (order.status !== 'awaiting_payment' || order.payment?.status !== 'pending') {
          throw buildDomainError('ORDER_NOT_CANCELLABLE', 'Cette commande ne peut plus être supprimée', {
            orderId,
            status: order.status,
            paymentStatus: order.payment?.status,
          });
        }

        if ((order.items || []).some((item) => item.supplierBatchId || item.supplierOrderedQty !== undefined)) {
          throw buildDomainError('ORDER_NOT_CANCELLABLE', 'Une commande fournisseur doit être vérifiée par le responsable Boutique avant annulation.');
        }

        const physicalRows = [];
        const seenUnitIds = new Set();
        for (const item of Array.isArray(order.items) ? order.items : []) {
          for (const unitId of item.physicalStockUnitIds || []) {
            if (seenUnitIds.has(unitId) || Number(item.productSnapshot?.reservedQty || 0) > 0) {
              throw buildDomainError('ORDER_NOT_CANCELLABLE', 'La réservation doit être vérifiée par le responsable Boutique.');
            }
            seenUnitIds.add(unitId);
            const ref = clubRef.collection('boutique_physical_stock_units').doc(unitId);
            const snap = await transaction.get(ref);
            const unit = snap.exists ? snap.data() : null;
            if (!unit || unit.customerOrderId !== orderId || unit.customerLineId !== item.lineId
                || unit.productId !== item.productId || unit.variantId !== item.variantId
                || unit.destination !== 'customer_reserved' || unit.saleStatus !== 'sale_ready'
                || unit.finish !== 'not_required_reviewed' || unit.requiresEmbroidery !== false
                || unit.transportMissionId || unit.pickupMissionId || unit.handover || unit.inventoryExcluded) {
              throw buildDomainError('ORDER_NOT_CANCELLABLE', 'La pièce réservée doit être vérifiée par le responsable Boutique.');
            }
            physicalRows.push({ ref, unit });
          }
        }

        const releaseRows = [];
        for (const item of Array.isArray(order.items) ? order.items : []) {
          const reservedQty = Number(item.productSnapshot?.reservedQty || 0);
          if (!item.productId || !item.variantId || reservedQty <= 0) continue;

          const productRef = clubRef.collection('products').doc(item.productId);
          const productSnap = await transaction.get(productRef);
          if (!productSnap.exists) continue;

          const product = productSnap.data() || {};
          const variants = Array.isArray(product.variants) ? product.variants : [];
          const variantIndex = variants.findIndex((variant) => variant?.id === item.variantId);
          if (variantIndex === -1) continue;

          const variant = { ...variants[variantIndex] };
          variant.stockCount = Number(variant.stockCount || 0) + reservedQty;
          variants[variantIndex] = variant;
          releaseRows.push({ productRef, variants, item, reservedQty });
        }

        for (const row of releaseRows) {
          transaction.update(row.productRef, {
            variants: row.variants,
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });

          transaction.set(inventoryMutationsRef.doc(), {
            productId: row.item.productId,
            variantId: row.item.variantId,
            change: row.reservedQty,
            reason: 'release',
            orderId,
            byUserId: request.auth.uid,
            timestamp: admin.firestore.Timestamp.now(),
            createdAt: admin.firestore.FieldValue.serverTimestamp(),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
        }

        const now = admin.firestore.Timestamp.now();
        for (const { ref, unit } of physicalRows) {
          transaction.update(ref, {
            destination: 'free', customerOrderId: null, customerLineId: null, customerName: null,
            updatedAt: now,
            history: [...(unit.history || []), {
              kind: 'destination_changed', at: now, by: request.auth.uid,
              from: 'customer_reserved', to: 'free', note: `Annulation ${order.orderNumber || orderId}`,
            }],
          });
          transaction.set(inventoryMutationsRef.doc(), {
            productId: unit.productId, variantId: unit.variantId, unitId: ref.id,
            change: 1, reason: 'release', orderId, byUserId: request.auth.uid,
            timestamp: now, createdAt: admin.firestore.FieldValue.serverTimestamp(),
            updatedAt: admin.firestore.FieldValue.serverTimestamp(),
          });
        }

        transaction.set(orderRef, {
          status: 'cancelled',
          payment: {
            ...order.payment,
            status: 'cancelled',
          },
          cancelledAt: admin.firestore.FieldValue.serverTimestamp(),
          cancelledBy: request.auth.uid,
          updatedAt: admin.firestore.FieldValue.serverTimestamp(),
        }, { merge: true });
      });

      return { success: true };
    } catch (error) {
      throw mapErrorToHttps(error, HttpsError);
    }
}
exports.cancelBoutiqueOrderHandler = cancelBoutiqueOrderHandler;
exports.cancelBoutiqueOrder = onCall({ region: REGION, memory: '256MiB', timeoutSeconds: 30, maxInstances: 10 }, cancelBoutiqueOrderHandler);
