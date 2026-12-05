package com.example.video_converter

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import com.android.billingclient.api.*
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.PublicKey
import java.security.Signature
import java.security.spec.X509EncodedKeySpec

/** Process-local store transport. No media, account, server or persisted entitlement state. */
internal class CommercePlatform private constructor(context: Context, private val engine: FlutterEngine) {
    companion object {
        private const val SUB = "clipsail_pro"
        private const val LIFE = "clipsail_pro_lifetime"
        private const val TIMEOUT = 20_000L
        private var current: CommercePlatform? = null
        fun attach(activity: Activity, engine: FlutterEngine): CommercePlatform {
            val existing = current
            val bridge = if (existing != null && existing.engine === engine && !existing.closed) existing
                else { existing?.close(); CommercePlatform(activity.applicationContext, engine).also { current = it } }
            bridge.activity = WeakReference(activity)
            return bridge
        }
    }

    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private var activity = WeakReference<Activity>(null)
    private var foreground = false
    private var closed = false
    private var sink: EventChannel.EventSink? = null
    private val methods = MethodChannel(engine.dartExecutor.binaryMessenger, "video_converter/commerce")
    private val events = EventChannel(engine.dartExecutor.binaryMessenger, "video_converter/commerce_events")
    private val key: PublicKey? = try {
        val encoded = BuildConfig.CLIPSAIL_PLAY_BILLING_PUBLIC_KEY.trim()
        if (encoded.isEmpty()) null else KeyFactory.getInstance("RSA").generatePublic(
            X509EncodedKeySpec(Base64.decode(encoded, Base64.DEFAULT)))
    } catch (_: Exception) { null }
    private val configured get() = key != null && app.packageName == "app.clipsail.converter"
    private var connecting = false
    private val connectionWaiters = mutableListOf<(Boolean) -> Unit>()
    private val outstanding = mutableSetOf<Reply>()
    private var launched = false
    private var checkoutProductId: String? = null
    private var launchGeneration = 0
    private var catalog = emptyMap<String, Choice>()
    private val billing = BillingClient.newBuilder(app)
        .setListener { result, purchases -> onMain {
            if (!closed) {
                // Old pending-payment/renewal callbacks can arrive during a
                // different checkout. An unrelated OK event must not unlock it.
                val checkout = checkoutProductId
                val belongs = checkout != null && (result.responseCode != BillingClient.BillingResponseCode.OK ||
                    purchases.orEmpty().any { known(it) && signed(it) && it.products.single() == checkout })
                if (belongs) { launched = false; checkoutProductId = null; ++launchGeneration }
                when (result.responseCode) {
                    BillingClient.BillingResponseCode.OK -> purchases.orEmpty().forEach { purchase ->
                        if (known(purchase)) emit(purchaseUpdate(purchase))
                    }
                    BillingClient.BillingResponseCode.USER_CANCELED -> emit(update("canceled"))
                    else -> emit(update("failed"))
                }
                // A callback is an event, not current access. Reconcile even for
                // ITEM_ALREADY_OWNED or a lost earlier callback; never auto-ack.
                refreshEvents()
            }
        } }
        .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
        .enableAutoServiceReconnection()
        .build()
    private val engineListener = object : FlutterEngine.EngineLifecycleListener {
        override fun onPreEngineRestart() { /* Keep the listener/client across Dart restarts. */ }
        override fun onEngineWillDestroy() {
            // FlutterEngine.destroy iterates its live listener set. Removing
            // this listener here would invalidate that iteration.
            close(removeEngineListener = false)
        }
    }

    init {
        engine.addEngineLifecycleListener(engineListener)
        methods.setMethodCallHandler { call, result -> onMain { handle(call, Reply(result)) } }
        events.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink) { sink = eventSink; refreshEvents() }
            override fun onCancel(arguments: Any?) { sink = null }
        })
    }

    fun resume(host: Activity) {
        if (activity.get() !== host || closed) return
        foreground = true
        refreshEvents()
    }
    fun pause(host: Activity) { if (activity.get() === host) foreground = false }
    fun detach(host: Activity) {
        if (activity.get() === host) { foreground = false; activity.clear() }
    }
    private fun close(removeEngineListener: Boolean = true) {
        if (closed) return
        closed = true
        connectionWaiters.toList().also { connectionWaiters.clear() }.forEach { it(false) }
        outstanding.toList().forEach { it.fail("Store connection closed.") }
        billing.endConnection()
        methods.setMethodCallHandler(null); events.setStreamHandler(null); sink = null
        if (removeEngineListener) engine.removeEngineLifecycleListener(engineListener)
        if (current === this) current = null
    }
    private fun onMain(action: () -> Unit) { if (Looper.myLooper() == Looper.getMainLooper()) action() else main.post(action) }
    private fun emit(value: Map<String, Any?>) { sink?.success(value) }
    private fun refreshEvents() {
        if (!configured || closed || !foreground) return
        query { rows ->
            if (!closed && foreground) {
                // Async foreground observations invalidate stale access even if
                // Play now has no purchases or only pending payment. Method
                // query/refresh responses never emit this event (no feedback loop).
                if (rows.isNullOrEmpty() || rows.any { it.purchaseState == Purchase.PurchaseState.PENDING }) emit(update("unavailable"))
                rows?.forEach { emit(purchaseUpdate(it)) }
            }
        }
    }
    private inner class Reply(private val result: MethodChannel.Result) {
        private var done = false
        private val timeout = Runnable { fail("Store request timed out.") }
        init { outstanding.add(this); main.postDelayed(timeout, TIMEOUT) }
        val active get() = !done && !closed
        fun success(value: Any?) { if (!done) { done = true; main.removeCallbacks(timeout); outstanding.remove(this); result.success(value) } }
        fun fail(message: String) { if (!done) { done = true; main.removeCallbacks(timeout); outstanding.remove(this); result.error("commerceUnavailable", message, null) } }
        fun missing() { if (!done) { done = true; main.removeCallbacks(timeout); outstanding.remove(this); result.notImplemented() } }
    }
    private fun connect(callback: (Boolean) -> Unit) {
        if (closed || !configured) { callback(false); return }
        if (billing.isReady) { callback(true); return }
        var completed = false
        val waiter: (Boolean) -> Unit = { ok -> if (!completed) { completed = true; callback(ok) } }
        connectionWaiters.add(waiter)
        main.postDelayed({ if (!completed) { connectionWaiters.remove(waiter); if (connectionWaiters.isEmpty()) connecting = false; waiter(false) } }, TIMEOUT)
        if (connecting) return
        connecting = true
        try {
            billing.startConnection(object : BillingClientStateListener {
                override fun onBillingSetupFinished(result: BillingResult) = onMain {
                    connecting = false
                    val ok = !closed && result.responseCode == BillingClient.BillingResponseCode.OK
                    connectionWaiters.toList().also { connectionWaiters.clear() }.forEach { it(ok) }
                }
                override fun onBillingServiceDisconnected() = onMain {
                    connecting = false
                    main.postDelayed({ if (!closed && foreground) refreshEvents() }, 1_000)
                }
            })
        } catch (_: Exception) {
            connecting = false
            connectionWaiters.toList().also { connectionWaiters.clear() }.forEach { it(false) }
        }
    }

    private fun handle(call: MethodCall, reply: Reply) {
        try {
            when (call.method) {
                "loadCatalog" -> if (!configured) reply.success(catalogReply("unconfigured", emptyList())) else load { choices ->
                    if (reply.active) {
                        catalog = choices?.associateBy { it.fields["selectionId"] as String }.orEmpty()
                        reply.success(catalogReply(if (choices == null) "unavailable" else "available", choices.orEmpty()))
                    }
                }
                "queryCurrentPurchases" -> query { rows -> if (reply.active) reply.success(mapOf(
                    "availability" to availability(rows), "purchases" to rows.orEmpty().map { purchaseUpdate(it) })) }
                "restore" -> query { rows -> if (reply.active) reply.success(rows?.map { purchaseUpdate(it) } ?: listOf(update("unavailable"))) }
                "refreshEntitlement", "verifyPurchase" -> query { rows -> if (reply.active) {
                    val requested = if (call.method == "verifyPurchase") call.arguments as? Map<*, *> else null
                    // verifyPurchase accepts the update itself; no caller evidence grants access.
                    if (call.method == "verifyPurchase" && (requested == null || rows == null || rows.none { exactUpdate(it, requested) })) reply.success(entitlement(null))
                    else reply.success(entitlement(rows))
                } }
                "purchase" -> purchase(call.arguments as? Map<*, *>, reply)
                "completeDelivery" -> complete(call.arguments as? Map<*, *>, reply)
                "manageSubscriptions" -> {
                    val host = activity.get()
                    if (host == null || !foreground || host.isFinishing || host.isDestroyed) reply.fail("Open the app to manage subscriptions.")
                    else {
                        host.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(
                            "https://play.google.com/store/account/subscriptions?sku=$SUB&package=${app.packageName}")))
                        reply.success(null)
                    }
                }
                else -> reply.missing()
            }
        } catch (_: Exception) { reply.fail("Store request unavailable.") }
    }

    private data class Choice(val detail: ProductDetails, val token: String, val fields: Map<String, Any?>)
    private fun catalogReply(availability: String, choices: List<Choice>) = mapOf(
        "availability" to availability, "products" to choices.map { it.fields })
    private fun <T> bounded(callback: (T?) -> Unit): (T?) -> Unit {
        var finished = false
        val timeout = Runnable { if (!finished) { finished = true; callback(null) } }
        main.postDelayed(timeout, TIMEOUT)
        return { value -> if (!finished) { finished = true; main.removeCallbacks(timeout); callback(if (closed) null else value) } }
    }
    private fun load(callback: (List<Choice>?) -> Unit) {
        val finish = bounded(callback)
        loadConnected(finish)
    }
    private fun loadConnected(callback: (List<Choice>?) -> Unit) = connect { ready ->
        if (!ready) callback(null) else {
            var remaining = 2
            var failed = false
            val found = mutableListOf<Choice>()
            listOf(BillingClient.ProductType.SUBS to SUB, BillingClient.ProductType.INAPP to LIFE).forEach { (type, id) ->
                val params = QueryProductDetailsParams.newBuilder().setProductList(listOf(
                    QueryProductDetailsParams.Product.newBuilder().setProductId(id).setProductType(type).build())).build()
                try { billing.queryProductDetailsAsync(params) { result, details -> onMain {
                    if (result.responseCode != BillingClient.BillingResponseCode.OK) failed = true
                    else details.productDetailsList.filter { it.productId == id && it.productType == type }.forEach { product ->
                        if (type == BillingClient.ProductType.SUBS) {
                            product.subscriptionOfferDetails.orEmpty().filter { it.offerId == null && it.installmentPlanDetails == null }.forEach { offer ->
                                val period = when (offer.basePlanId) { "monthly" -> "month"; "annual" -> "year"; else -> null }
                                val phase = offer.pricingPhases.pricingPhaseList.singleOrNull()
                                if (period != null && phase != null && phase.recurrenceMode == ProductDetails.RecurrenceMode.INFINITE_RECURRING &&
                                    phase.billingPeriod == (if (period == "month") "P1M" else "P1Y") &&
                                    offer.offerToken.isNotBlank() && phase.formattedPrice.isNotBlank()) {
                                    found.add(choice(product, period, "subscription", period, offer.basePlanId, offer.offerToken, phase.formattedPrice))
                                }
                            }
                        } else {
                            // An unambiguous non-discounted buy option only; no rental/preorder access.
                            val offers = product.oneTimePurchaseOfferDetailsList.orEmpty().filter {
                                it.rentalDetails == null && it.preorderDetails == null && it.offerId.isNullOrEmpty() &&
                                    !it.purchaseOptionId.isNullOrBlank() && !it.offerToken.isNullOrBlank() && it.formattedPrice.isNotBlank()
                            }
                            offers.singleOrNull()?.let { offer ->
                                val token = offer.offerToken?.takeIf { it.isNotBlank() }
                                if (token != null) found.add(choice(product, "lifetime", "nonConsumable", null, null, token, offer.formattedPrice))
                            }
                        }
                    }
                    if (--remaining == 0) callback(if (failed || found.map { it.fields["selectionId"] }.distinct().size != found.size) null else found)
                } } } catch (_: Exception) { failed = true; if (--remaining == 0) callback(null) }
            }
        }
    }
    private fun choice(product: ProductDetails, id: String, kind: String, period: String?, plan: String?, token: String, price: String) = Choice(product, token, mapOf(
        "selectionId" to id, "platform" to "google", "productId" to product.productId, "kind" to kind,
        "period" to period, "basePlanId" to plan, "offerId" to null, "offerToken" to token,
        "title" to product.title, "localizedPrice" to price))

    /** Both query types must succeed. No empty-success interpretation of partial or invalid ownership. */
    private fun query(callback: (List<Purchase>?) -> Unit) {
        val finish = bounded(callback)
        queryConnected(finish)
    }
    private fun queryConnected(callback: (List<Purchase>?) -> Unit) = connect { ready ->
        if (!ready) callback(null) else {
            var remaining = 2
            var failed = false
            val found = mutableListOf<Purchase>()
            listOf(BillingClient.ProductType.SUBS, BillingClient.ProductType.INAPP).forEach { type ->
                try { billing.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(type).build()) { result, purchases -> onMain {
                    if (result.responseCode != BillingClient.BillingResponseCode.OK) failed = true
                    else purchases.forEach { p ->
                        if (p.products.any { it == SUB || it == LIFE }) {
                            if (!known(p) || (p.products.single() == SUB) != (type == BillingClient.ProductType.SUBS) || !signed(p)) failed = true
                            else if (!p.isSuspended && p.purchaseState in listOf(Purchase.PurchaseState.PURCHASED, Purchase.PurchaseState.PENDING)) found.add(p)
                        }
                    }
                    if (--remaining == 0) callback(if (failed) null else found.distinctBy { it.purchaseToken })
                } } } catch (_: Exception) { failed = true; if (--remaining == 0) callback(null) }
            }
        }
    }
    private fun known(p: Purchase) = p.packageName == app.packageName && p.products.size == 1 && p.products.single() in listOf(SUB, LIFE) && p.purchaseToken.isNotBlank() && p.quantity == 1
    private fun signed(p: Purchase): Boolean = try {
        known(p) && key != null && Signature.getInstance("SHA1withRSA").run {
            initVerify(key); update(p.originalJson.toByteArray(Charsets.UTF_8)); verify(Base64.decode(p.signature, Base64.DEFAULT))
        }
    } catch (_: Exception) { false }
    private fun digest(value: String) = MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it.toInt() and 255) }
    private fun handle(p: Purchase) = digest("google\u0000${p.purchaseToken}")
    private fun evidence(p: Purchase) = digest("${p.originalJson}\u0000${p.signature}")
    private fun update(status: String) = mapOf<String, Any?>("status" to status, "transactionHandle" to null, "verificationEvidence" to null)
    private fun purchaseUpdate(p: Purchase): Map<String, Any?> {
        if (!signed(p) || p.isSuspended) return update("failed")
        val status = when (p.purchaseState) { Purchase.PurchaseState.PURCHASED -> "purchased"; Purchase.PurchaseState.PENDING -> "pending"; else -> "failed" }
        return mapOf("status" to status, "transactionHandle" to handle(p), "verificationEvidence" to if (status == "purchased") evidence(p) else null)
    }
    private fun product(p: Purchase) = mapOf("platform" to "google", "productId" to p.products.single(), "kind" to if (p.products.single() == LIFE) "nonConsumable" else "subscription")
    private fun exactUpdate(p: Purchase, value: Map<*, *>) = p.purchaseState == Purchase.PurchaseState.PURCHASED && signed(p) && !p.isSuspended &&
        value["status"] == "purchased" && value["transactionHandle"] == handle(p) && value["verificationEvidence"] == evidence(p)
    private fun availability(rows: List<Purchase>?) = if (!configured) "unconfigured" else if (rows == null) "unavailable" else "available"
    private fun entitlement(rows: List<Purchase>?): Map<String, Any?> {
        val owned = rows.orEmpty().filter { it.purchaseState == Purchase.PurchaseState.PURCHASED && signed(it) && !it.isSuspended }
        val winner = owned.firstOrNull { it.products.single() == LIFE } ?: owned.firstOrNull()
        return mapOf("entitlement" to mapOf("status" to if (rows == null) "unavailable" else if (winner == null) "none" else "active",
            "source" to if (rows == null) "unavailable" else "platformCurrent", "platform" to "google",
            "kind" to winner?.let { product(it)["kind"] }, "checkedAtMs" to System.currentTimeMillis(), "expiresAtMs" to null),
            "deliveries" to owned.filter { !it.isAcknowledged }.map { mapOf("update" to purchaseUpdate(it), "product" to product(it)) })
    }

    private fun purchase(selection: Map<*, *>?, reply: Reply) {
        if (!configured || launched || selection == null) { reply.success(update("unavailable")); return }
        val id = selection["selectionId"] as? String
        val displayed = catalog[id]
        val keys = listOf("selectionId", "platform", "productId", "kind", "period", "basePlanId", "offerId", "offerToken")
        if (displayed == null || keys.any { selection[it] != displayed.fields[it] }) { reply.success(update("unavailable")); return }
        // Reserve before async queries, so concurrent checkout requests cannot race.
        launched = true
        val generation = ++launchGeneration
        // A wall-clock timeout cannot establish that the Play sheet closed.
        // Method replies are bounded separately; only the purchase callback or a
        // new client after engine shutdown clears this in-flight checkout lock.
        fun refuse(reason: String? = null) {
            if (generation == launchGeneration) { launched = false; checkoutProductId = null; ++launchGeneration }
            if (reply.active) reply.success(update("unavailable") + if (reason == null) emptyMap() else mapOf("reason" to reason))
        }
        query { rows ->
            if (!reply.active || generation != launchGeneration) { refuse(); return@query }
            if (rows == null || rows.any { it.purchaseState == Purchase.PurchaseState.PENDING }) { refuse(); return@query }
            if (rows.any { it.products.single() == LIFE }) { refuse("alreadyOwned"); return@query }
            if (displayed.fields["kind"] == "nonConsumable" && rows.any { it.products.single() == SUB }) {
                refuse("manageSubscriptions"); return@query
            }
            // Purchase has no basePlanId. Never guess it from a cached checkout or start a second subscription.
            if (displayed.fields["kind"] == "subscription" && rows.any { it.products.single() == SUB }) {
                refuse("manageSubscriptions"); return@query
            }
            load { fresh ->
                if (!reply.active || generation != launchGeneration) { refuse(); return@load }
                val choice = fresh?.singleOrNull { it.fields["selectionId"] == id }
                val host = activity.get()
                if (choice == null || choice.fields != displayed.fields || host == null || !foreground || host.isFinishing || host.isDestroyed) { refuse(); return@load }
                try {
                    val item = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(choice.detail).setOfferToken(choice.token).build()
                    checkoutProductId = choice.detail.productId
                    val result = billing.launchBillingFlow(host, BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(item)).build())
                    if (result.responseCode == BillingClient.BillingResponseCode.OK) reply.success(update("purchasing"))
                    else { refuse(); }
                } catch (_: Exception) { refuse() }
            }
        }
    }
    private fun complete(args: Map<*, *>?, reply: Reply) {
        val requested = args?.get("update") as? Map<*, *>
        val requestedProduct = args?.get("product") as? Map<*, *>
        if (args?.get("action") != "acknowledgeGooglePurchase" || requested == null || requestedProduct == null) { reply.fail("Invalid completion request."); return }
        query { rows ->
            if (!reply.active) return@query
            val p = rows?.singleOrNull { exactUpdate(it, requested) && product(it) == requestedProduct }
            if (p == null) { reply.fail("Current purchase could not be verified."); return@query }
            if (p.isAcknowledged) { reply.success(null); return@query }
            try {
                billing.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(p.purchaseToken).build()) { result -> onMain {
                    if (reply.active) {
                        if (result.responseCode == BillingClient.BillingResponseCode.OK) reply.success(null)
                        else reply.fail("Purchase acknowledgement unavailable.")
                    }
                } }
            } catch (_: Exception) { reply.fail("Purchase acknowledgement unavailable.") }
        }
    }
}
