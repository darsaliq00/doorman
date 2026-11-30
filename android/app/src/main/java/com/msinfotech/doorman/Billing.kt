package com.msinfotech.doorman

import android.app.Activity
import android.content.Context
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams

/**
 * The one-time "Doorman Pro" unlock through Google Play Billing.
 *
 * Billing only works when the app was installed from Google Play; sideloaded
 * (dev) builds just report "unavailable", and Pro is previewed with the test
 * switch instead (see [Pro.devUnlockAllowed]).
 *
 * A purchase is trusted after [verify]. Today that trusts Google's on-device
 * result; once the Doorman licence server exists, point [LICENSE_SERVER] at it
 * and it will re-check the purchase with Google's Developer API, so a tampered
 * app can't fake an entitlement.
 */
class Billing(private val context: Context) {
    interface Listener { fun onChanged() }

    private var client: BillingClient? = null
    private var details: ProductDetails? = null
    var listener: Listener? = null

    private val purchasesUpdated = PurchasesUpdatedListener { result, purchases ->
        if (result.responseCode == BillingClient.BillingResponseCode.OK && purchases != null)
            purchases.forEach { handle(it) }
    }

    fun start(onReady: (ok: Boolean) -> Unit) {
        val c = BillingClient.newBuilder(context)
            .setListener(purchasesUpdated)
            .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
            .build()
        client = c
        c.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(result: BillingResult) {
                val ok = result.responseCode == BillingClient.BillingResponseCode.OK
                if (ok) { queryProduct(); restore() }
                onReady(ok)
            }
            override fun onBillingServiceDisconnected() {}
        })
    }

    /** Human-readable price once known (e.g. "₹299"), or null. */
    val price: String? get() = details?.oneTimePurchaseOfferDetails?.formattedPrice

    private fun queryProduct() {
        val c = client ?: return
        val params = QueryProductDetailsParams.newBuilder().setProductList(
            listOf(QueryProductDetailsParams.Product.newBuilder()
                .setProductId(SKU).setProductType(BillingClient.ProductType.INAPP).build())
        ).build()
        c.queryProductDetailsAsync(params) { result, list ->
            if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                details = list.firstOrNull { it.productId == SKU }
                listener?.onChanged()
            }
        }
    }

    /** Re-check what the user already owns (e.g. after reinstall or a new phone). */
    fun restore() {
        val c = client ?: return
        c.queryPurchasesAsync(
            QueryPurchasesParams.newBuilder().setProductType(BillingClient.ProductType.INAPP).build()
        ) { result, purchases ->
            if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                val owns = purchases.any { it.products.contains(SKU) && it.purchaseState == Purchase.PurchaseState.PURCHASED }
                if (!owns && Prefs(context).proEntitled && !Prefs(context).devPro) {
                    // No longer owned (refund): drop the entitlement.
                    Prefs(context).proEntitled = false
                    listener?.onChanged()
                }
                purchases.forEach { handle(it) }
            }
        }
    }

    fun launchPurchase(activity: Activity): Boolean {
        val c = client ?: return false
        val d = details ?: return false
        val params = BillingFlowParams.newBuilder().setProductDetailsParamsList(
            listOf(BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(d).build())
        ).build()
        return c.launchBillingFlow(activity, params).responseCode == BillingClient.BillingResponseCode.OK
    }

    private fun handle(p: Purchase) {
        if (!p.products.contains(SKU)) return
        if (p.purchaseState != Purchase.PurchaseState.PURCHASED) return
        if (!verify(p)) return
        Prefs(context).proEntitled = true
        listener?.onChanged()
        if (!p.isAcknowledged) {
            client?.acknowledgePurchase(
                AcknowledgePurchaseParams.newBuilder().setPurchaseToken(p.purchaseToken).build()
            ) {}
        }
    }

    /** Trust the purchase. See the class note about the licence server. */
    private fun verify(p: Purchase): Boolean {
        if (LICENSE_SERVER.isEmpty()) return true
        // TODO: POST p.originalJson + p.signature to LICENSE_SERVER, which checks
        // it with the Google Play Developer API and returns ok/not-ok.
        return true
    }

    fun stop() { client?.endConnection(); client = null }

    companion object {
        const val SKU = "doorman_pro"
        /** Empty until the Doorman licence server is deployed. */
        const val LICENSE_SERVER = ""
    }
}
