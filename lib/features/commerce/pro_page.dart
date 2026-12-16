import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../branding/app_identity.dart';
import '../../commerce/commerce_controller.dart';
import '../../commerce/entitlement_verifier.dart';
import '../../commerce/store_contract.dart';
import '../../shared/widgets/page_content.dart';
import '../help/privacy_page.dart';
import '../settings/project_link.dart';
import '../../l10n/app_strings.dart';

class ProPage extends StatefulWidget {
  const ProPage({super.key, required this.commerce});
  final CommerceController commerce;
  @override
  State<ProPage> createState() => _ProPageState();
}

class _ProPageState extends State<ProPage> {
  String _choice = 'month';
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.commerce,
    builder: (context, _) {
      final commerce = widget.commerce;
      final appleLinks = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
      final products = [...commerce.catalog.products]
        ..sort(
          (a, b) => ['month', 'year', 'lifetime']
              .indexOf(a.selection.selectionId)
              .compareTo(
                ['month', 'year', 'lifetime'].indexOf(b.selection.selectionId),
              ),
        );
      final selected = products
          .where((p) => p.selection.selectionId == _choice)
          .firstOrNull;
      final active = commerce.entitlementStatus == EntitlementStatus.active;
      final lifetime =
          active &&
          commerce.lastVerification?.kind == StoreProductKind.nonConsumable;
      final proof = commerce.lastVerification;
      final manageGoogleSubscription =
          active &&
          proof?.status == EntitlementStatus.active &&
          proof?.source == EntitlementSource.platformCurrent &&
          proof?.platform == StorePlatform.google &&
          proof?.kind == StoreProductKind.subscription;
      final covered =
          lifetime ||
          active && selected?.selection.kind == StoreProductKind.nonConsumable;
      final inFlight =
          commerce.purchaseStatus == PurchaseStatus.pending ||
          commerce.purchaseStatus == PurchaseStatus.purchasing;
      final canBuy =
          !commerce.busy &&
          !inFlight &&
          !commerce.deliveryPending &&
          !covered &&
          !manageGoogleSubscription &&
          selected != null &&
          commerce.catalog.availability == StoreAvailability.available;
      return Scaffold(
        appBar: AppBar(title: const Text('ClipSail Pro')),
        body: SafeArea(
          child: PageContent(
            children: [
              Text(
                context.tr('Save repeated work'),
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 12),
              Text(
                context.tr(
                  'Batch conversions, saved presets, advanced controls, WAV and compression samples on supported devices.',
                ),
              ),
              const SizedBox(height: 12),
              Text(
                context.tr(
                  'Basic conversion, trim, rotate, mute and your existing results stay available for free. No ads or watermarks.',
                ),
              ),
              const SizedBox(height: 16),
              if (active)
                Text(
                  lifetime
                      ? context.tr('Lifetime Pro is active.')
                      : context.tr('Pro subscription is active.'),
                  key: const ValueKey('pro-current-entitlement'),
                ),
              for (final product in products)
                ListTile(
                  key: ValueKey('pro-offer-${product.selection.selectionId}'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(switch (product.selection.selectionId) {
                    'month' => context.tr('Monthly Pro'),
                    'year' => context.tr('Annual Pro'),
                    _ => context.tr('Lifetime Pro'),
                  }),
                  subtitle: Text(
                    context.tr(
                      switch (product.selection.period) {
                        StoreBillingPeriod.month =>
                          '{0} per month · auto-renews',
                        StoreBillingPeriod.year => '{0} per year · auto-renews',
                        null => '{0} once · no recurring charge',
                      },
                      [product.localizedPrice],
                    ),
                  ),
                  trailing: Icon(
                    _choice == product.selection.selectionId
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  selected: _choice == product.selection.selectionId,
                  onTap: commerce.busy || inFlight
                      ? null
                      : () => setState(
                          () => _choice = product.selection.selectionId,
                        ),
                ),
              if (products.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    context.tr(
                      'Store offers are unavailable. You can keep using the free tools and your results.',
                    ),
                  ),
                ),
              if (covered && !lifetime)
                Text(
                  context.tr(
                    'Your current subscription already covers Pro. Manage it before buying lifetime.',
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  context.trComposed(_status(commerce)),
                  key: const ValueKey('pro-purchase-status'),
                ),
              ),
              FilledButton(
                key: ValueKey(
                  manageGoogleSubscription
                      ? 'pro-manage-current-subscription'
                      : 'pro-buy',
                ),
                onPressed: manageGoogleSubscription
                    ? (!commerce.busy && !inFlight
                          ? commerce.manageSubscriptions
                          : null)
                    : (canBuy ? () => commerce.purchase(_choice) : null),
                child: Text(
                  manageGoogleSubscription
                      ? context.tr('Manage subscription')
                      : selected == null
                      ? context.tr('Select a plan')
                      : selected.selection.kind ==
                            StoreProductKind.nonConsumable
                      ? context.tr('Buy lifetime · {0}', [
                          selected.localizedPrice,
                        ])
                      : context.tr('Subscribe · {0}{1}', [
                          selected.localizedPrice,
                          context.tr(
                            selected.selection.period ==
                                    StoreBillingPeriod.month
                                ? ' per month'
                                : ' per year',
                          ),
                        ]),
                ),
              ),
              TextButton(
                onPressed: commerce.busy ? null : commerce.restore,
                child: Text(context.tr('Restore purchases')),
              ),
              TextButton(
                onPressed: commerce.busy ? null : commerce.manageSubscriptions,
                child: Text(context.tr('Manage subscriptions')),
              ),
              TextButton(
                key: const ValueKey('pro-check-purchases'),
                onPressed: commerce.busy ? null : commerce.refresh,
                child: Text(context.tr('Check purchase status')),
              ),
              TextButton(
                onPressed: commerce.busy || inFlight
                    ? null
                    : commerce.initialize,
                child: Text(context.tr('Refresh store offers')),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(context.tr('Not now')),
              ),
              Text(
                context.tr(
                  'Subscriptions renew automatically unless canceled through your store account. The full recurring charge is shown above. Lifetime covers this app’s Pro local-workflow tier and improvements to that tier. Purchases do not transfer between Apple and Google or from an earlier app.',
                ),
              ),
              Wrap(
                children: [
                  if (appleLinks) ...[
                    TextButton.icon(
                      onPressed: () => openProjectLink(
                        context,
                        'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/',
                      ),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: Text(context.tr('Terms')),
                    ),
                    TextButton.icon(
                      onPressed: () => openProjectLink(
                        context,
                        'https://${AppIdentity.website}/privacy',
                      ),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: Text(context.tr('Privacy')),
                    ),
                  ],
                  TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(builder: (_) => const ProTermsPage()),
                    ),
                    child: Text(
                      appleLinks
                          ? context.tr('Pro purchase terms')
                          : context.tr('Terms'),
                    ),
                  ),
                  if (!appleLinks)
                    TextButton(
                      onPressed: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(builder: (_) => const PrivacyPage()),
                      ),
                      child: Text(context.tr('Privacy')),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );

  String _status(CommerceController commerce) {
    if (commerce.busy) return 'Checking with your store…';
    if (commerce.deliveryPending) {
      return 'Pro access is verified, but purchase completion could not be confirmed. Check purchase status before buying again.';
    }
    if (commerce.restoreFailed) {
      return commerce.entitlementStatus == EntitlementStatus.active
          ? 'Restore could not complete. Your current Pro access is verified. Check purchase status, or finish any store sign-in and try Restore purchases again.'
          : 'Restore could not complete. Check purchase status, or finish any store sign-in and try Restore purchases again. Your free tools and results remain available.';
    }
    if (commerce.entitlementStatus == EntitlementStatus.expired) {
      return commerce.purchaseStatus == PurchaseStatus.restored
          ? 'Purchases checked. Your Pro subscription has ended. Your free tools and results remain available.'
          : 'Your Pro subscription has ended. Your free tools and results remain available.';
    }
    if (commerce.entitlementStatus == EntitlementStatus.revoked ||
        commerce.entitlementStatus == EntitlementStatus.refunded) {
      return 'Pro access has ended. Your free tools and results remain available. Restore purchases to check your store account.';
    }
    if (commerce.purchaseBlock != null) {
      return switch (commerce.purchaseBlock!) {
        CommercePurchaseBlock.currentStateUnavailable => 'Current purchases could not be checked. Restore or refresh before trying again.',
        CommercePurchaseBlock.deliveryPending => 'The store still needs to confirm purchase completion. Check purchase status before buying again.',
        CommercePurchaseBlock.lifetimeAlreadyOwned =>
          'Lifetime already includes Pro. Another purchase is not needed.',
        CommercePurchaseBlock.subscriptionCoversLifetime => 'Your subscription already includes Pro. You can manage it in your store.',
      };
    }
    if (commerce.purchaseStatus == PurchaseStatus.idle &&
        commerce.entitlementStatus == EntitlementStatus.active) {
      return 'Pro is available. Return to your task and choose Start when ready.';
    }
    if (commerce.purchaseStatus == PurchaseStatus.idle &&
        commerce.entitlementStatus == EntitlementStatus.unavailable) {
      return 'Current Pro access could not be confirmed. Your free tools and results remain available.';
    }
    return switch (commerce.purchaseStatus) {
      PurchaseStatus.pending || PurchaseStatus.purchasing => 'Waiting for the store. No conversion will start automatically. Restore purchases to check a purchase whose outcome is uncertain.',
      PurchaseStatus.canceled =>
        'Purchase canceled. Your task and results are kept.',
      PurchaseStatus.failed || PurchaseStatus.unavailable => 'The store could not complete this action. Check your purchases with Restore or Manage subscriptions.',
      PurchaseStatus.purchased || PurchaseStatus.restored =>
        commerce.entitlementStatus == EntitlementStatus.active
            ? commerce.purchaseStatus == PurchaseStatus.restored
                  ? 'Purchases checked. Pro is available. Return to your task and choose Start when ready.'
                  : 'Pro is available. Return to your task and choose Start when ready.'
            : commerce.entitlementStatus == EntitlementStatus.none
            ? 'No current Pro purchase was found in this store account.'
            : 'Current Pro access could not be confirmed. Your free tools and results remain available.',
      _ => 'Choose a plan. Your store will confirm the purchase.',
    };
  }
}

class ProTermsPage extends StatelessWidget {
  const ProTermsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Pro purchase terms'))),
    body: SafeArea(
      child: PageContent(
        children: [
          Text(
            context.tr(
              'Monthly and annual Pro subscriptions renew automatically at the price and billing period confirmed by your store, unless you cancel in your Apple or Google account. Cancellation of renewal retains access through the paid period; the store handles refunds and applicable terms.',
            ),
          ),
          SizedBox(height: 16),
          Text(
            context.tr(
              'Lifetime is a one-time, non-consumable purchase for this app’s Pro local-workflow tier, including improvements to that tier. It does not include other apps or separately priced future services. Restore under the same store account. There is no Apple-to-Google transfer or automatic recognition of purchases in an earlier app.',
            ),
          ),
          SizedBox(height: 16),
          Text(
            context.tr(
              'Supported outputs and resource limits depend on your device. Existing results remain accessible after a subscription ends. Purchase never starts media processing or deletes an original. For help, contact hello@clipsail.app.',
            ),
          ),
        ],
      ),
    ),
  );
}
