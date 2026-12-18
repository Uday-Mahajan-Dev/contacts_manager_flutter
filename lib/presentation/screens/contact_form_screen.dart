import 'dart:async';

import 'package:contacts_manager/app/providers.dart';
import 'package:contacts_manager/app/router.dart';
import 'package:contacts_manager/app/theme/app_theme.dart';
import 'package:contacts_manager/core/errors/app_failure.dart';
import 'package:contacts_manager/domain/entities/contact.dart';
import 'package:contacts_manager/presentation/controllers/contact_detail_provider.dart';
import 'package:contacts_manager/presentation/controllers/contact_form_controller.dart';
import 'package:contacts_manager/presentation/widgets/app_centered_state_view.dart';
import 'package:contacts_manager/presentation/widgets/app_status_banner.dart';
import 'package:contacts_manager/presentation/widgets/responsive_content_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Offline-first Create (`contactLocalId == null`) and Edit Contact form screen.
class ContactFormScreen extends ConsumerStatefulWidget {
  const ContactFormScreen({this.contactLocalId, super.key});

  final String? contactLocalId;

  bool get isEditMode => contactLocalId != null;

  @override
  ConsumerState<ContactFormScreen> createState() => _ContactFormScreenState();
}

class _ContactFormScreenState extends ConsumerState<ContactFormScreen> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _firstNameController;
  late final TextEditingController _lastNameController;
  late final TextEditingController _emailController;
  late final TextEditingController _phoneController;
  late final TextEditingController _companyController;
  late final TextEditingController _jobTitleController;
  late final TextEditingController _cityController;
  late final TextEditingController _countryController;

  bool _hasPrefilled = false;
  bool _hasSubmittedOnce = false;
  bool _allowImmediatePop = false;
  bool _isDiscardDialogOpen = false;
  bool _wasDirty = false;

  String _initialFirstName = '';
  String _initialLastName = '';
  String _initialEmail = '';
  String _initialPhone = '';
  String _initialCompany = '';
  String _initialJobTitle = '';
  String _initialCity = '';
  String _initialCountry = '';

  @override
  void initState() {
    super.initState();
    _firstNameController = TextEditingController();
    _lastNameController = TextEditingController();
    _emailController = TextEditingController();
    _phoneController = TextEditingController();
    _companyController = TextEditingController();
    _jobTitleController = TextEditingController();
    _cityController = TextEditingController();
    _countryController = TextEditingController();
    for (final c in _allControllers) {
      c.addListener(_syncDirtyState);
    }
  }

  List<TextEditingController> get _allControllers => [
    _firstNameController,
    _lastNameController,
    _emailController,
    _phoneController,
    _companyController,
    _jobTitleController,
    _cityController,
    _countryController,
  ];

  bool get _isDirty =>
      _firstNameController.text != _initialFirstName ||
      _lastNameController.text != _initialLastName ||
      _emailController.text != _initialEmail ||
      _phoneController.text != _initialPhone ||
      _companyController.text != _initialCompany ||
      _jobTitleController.text != _initialJobTitle ||
      _cityController.text != _initialCity ||
      _countryController.text != _initialCountry;

  void _syncDirtyState() {
    final dirty = _isDirty;
    if (dirty != _wasDirty && mounted) {
      setState(() {
        _wasDirty = dirty;
      });
    }
  }

  @override
  void dispose() {
    for (final c in _allControllers) {
      c.removeListener(_syncDirtyState);
      c.dispose();
    }
    super.dispose();
  }

  void _prefillIfNeeded(Contact contact) {
    if (_hasPrefilled) {
      return;
    }
    _hasPrefilled = true;
    _initialFirstName = contact.firstName;
    _initialLastName = contact.lastName;
    _initialEmail = contact.email;
    _initialPhone = contact.phone;
    _initialCompany = contact.companyName ?? '';
    _initialJobTitle = contact.jobTitle ?? '';
    _initialCity = contact.city ?? '';
    _initialCountry = contact.country ?? '';

    _firstNameController.text = _initialFirstName;
    _lastNameController.text = _initialLastName;
    _emailController.text = _initialEmail;
    _phoneController.text = _initialPhone;
    _companyController.text = _initialCompany;
    _jobTitleController.text = _initialJobTitle;
    _cityController.text = _initialCity;
    _countryController.text = _initialCountry;
    _wasDirty = false;
  }

  void _navigateBack(BuildContext context) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      if (router.canPop()) {
        router.pop();
      } else {
        router.go(AppRoutes.home);
      }
      return;
    }
    Navigator.of(context).maybePop();
  }

  Future<void> _handleSubmit() async {
    final controller = ref.read(
      contactFormControllerProvider(widget.contactLocalId).notifier,
    );
    if (ref
        .read(contactFormControllerProvider(widget.contactLocalId))
        .isSubmitting) {
      return;
    }

    if (!_hasSubmittedOnce) {
      setState(() {
        _hasSubmittedOnce = true;
      });
    }

    final isValid = _formKey.currentState?.validate() ?? false;
    if (!isValid) {
      return;
    }

    final draft = ContactDraft(
      firstName: _firstNameController.text,
      lastName: _lastNameController.text,
      email: _emailController.text,
      phone: _phoneController.text,
      companyName: _companyController.text,
      jobTitle: _jobTitleController.text,
      city: _cityController.text,
      country: _countryController.text,
    );

    final saved = await controller.submit(draft);
    if (!mounted || saved == null) {
      if (mounted &&
          ref
              .read(contactFormControllerProvider(widget.contactLocalId))
              .fieldErrors
              .isNotEmpty) {
        _formKey.currentState?.validate();
      }
      return;
    }

    _allowImmediatePop = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(content: Text('Contact saved locally')),
    );
    _navigateBack(context);
  }

  void _handleCancel() {
    if (!_isDirty || _allowImmediatePop) {
      _navigateBack(context);
      return;
    }
    unawaited(_confirmDiscardAndExit());
  }

  Future<void> _confirmDiscardAndExit() async {
    final isSubmitting = ref
        .read(contactFormControllerProvider(widget.contactLocalId))
        .isSubmitting;
    if (_isDiscardDialogOpen || isSubmitting || !mounted) {
      return;
    }
    _isDiscardDialogOpen = true;
    try {
      final discard = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Discard changes?'),
          content: const Text(
            'You have unsaved changes. Are you sure you want to discard them?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Keep editing'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Discard'),
            ),
          ],
        ),
      );
      if (discard == true && mounted) {
        _allowImmediatePop = true;
        _navigateBack(context);
      }
    } finally {
      _isDiscardDialogOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final formState = ref.watch(
      contactFormControllerProvider(widget.contactLocalId),
    );
    final title = widget.isEditMode ? 'Edit Contact' : 'New Contact';

    return PopScope(
      canPop: !_wasDirty || _allowImmediatePop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_confirmDiscardAndExit());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(title),
          leading:
              (GoRouter.maybeOf(context)?.canPop() ??
                  Navigator.of(context).canPop())
              ? BackButton(onPressed: _handleCancel)
              : null,
        ),
        body: SafeArea(
          child: widget.isEditMode
              ? _buildEditBody(context, formState)
              : _buildFormScroll(context, formState),
        ),
      ),
    );
  }

  Widget _buildEditBody(BuildContext context, ContactFormState formState) {
    final localId = widget.contactLocalId!;
    final asyncContact = ref.watch(contactDetailProvider(localId));

    return asyncContact.when(
      loading: () => const _FormLoadingView(),
      error: (error, _) {
        final failure = error is AppFailure ? error : const StorageFailure();
        return AppCenteredStateView(
          icon: Icons.error_outline,
          iconColor: AppStatusColors.failed,
          title: "Couldn't load contact",
          description: failure.userMessage,
          action: FilledButton.icon(
            onPressed: () => _navigateBack(context),
            icon: const Icon(Icons.arrow_back),
            label: const Text('Back'),
          ),
        );
      },
      data: (contact) {
        if (contact == null) {
          return AppCenteredStateView(
            icon: Icons.person_off_outlined,
            iconColor: Theme.of(context).colorScheme.onSurfaceVariant,
            title: 'Contact not found',
            description:
                'This contact may have been deleted or is unavailable on this device.',
            action: FilledButton.icon(
              onPressed: () => _navigateBack(context),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Back'),
            ),
          );
        }
        _prefillIfNeeded(contact);
        return _buildFormScroll(context, formState);
      },
    );
  }

  Widget _buildFormScroll(BuildContext context, ContactFormState formState) {
    final validator = ref.watch(contactValidatorProvider);
    final notifier = ref.read(
      contactFormControllerProvider(widget.contactLocalId).notifier,
    );
    final submitFailure = formState.submitFailure;
    final showBannerFailure =
        submitFailure != null &&
        (submitFailure is! ValidationFailure ||
            submitFailure.fieldErrors.isEmpty);

    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: ResponsiveContentFrame(
        child: Form(
          key: _formKey,
          autovalidateMode: _hasSubmittedOnce
              ? AutovalidateMode.onUserInteraction
              : AutovalidateMode.disabled,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showBannerFailure) ...[
                AppStatusBanner(
                  tone: AppBannerTone.failure,
                  message: submitFailure.userMessage,
                ),
                const SizedBox(height: AppSpacing.lg),
              ],
              _FormSectionCard(
                title: 'Identity',
                children: [
                  TextFormField(
                    controller: _firstNameController,
                    enabled: !formState.isSubmitting,
                    textCapitalization: TextCapitalization.words,
                    keyboardType: TextInputType.name,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'First name *',
                      hintText: 'Enter first name',
                    ),
                    onChanged: (_) => notifier.clearFieldError('firstName'),
                    validator: (value) =>
                        formState.fieldErrors['firstName'] ??
                        validator.validateFirstName(value ?? ''),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: _lastNameController,
                    enabled: !formState.isSubmitting,
                    textCapitalization: TextCapitalization.words,
                    keyboardType: TextInputType.name,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Last name',
                      hintText: 'Optional',
                    ),
                    onChanged: (_) => notifier.clearFieldError('lastName'),
                    validator: (value) =>
                        formState.fieldErrors['lastName'] ??
                        validator.validateLastName(value ?? ''),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              _FormSectionCard(
                title: 'Contact',
                children: [
                  TextFormField(
                    controller: _emailController,
                    enabled: !formState.isSubmitting,
                    autocorrect: false,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Email',
                      hintText: 'Optional (name@example.com)',
                    ),
                    onChanged: (_) => notifier.clearFieldError('email'),
                    validator: (value) =>
                        formState.fieldErrors['email'] ??
                        validator.validateEmail(value),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: _phoneController,
                    enabled: !formState.isSubmitting,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Phone',
                      hintText: 'Optional (+1 555-0100)',
                    ),
                    onChanged: (_) => notifier.clearFieldError('phone'),
                    validator: (value) =>
                        formState.fieldErrors['phone'] ??
                        validator.validatePhone(value),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              _FormSectionCard(
                title: 'Work & Location',
                children: [
                  TextFormField(
                    controller: _companyController,
                    enabled: !formState.isSubmitting,
                    textCapitalization: TextCapitalization.words,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Company',
                      hintText: 'Optional',
                    ),
                    onChanged: (_) => notifier.clearFieldError('companyName'),
                    validator: (value) =>
                        formState.fieldErrors['companyName'] ??
                        validator.validateOptionalText(
                          value,
                          fieldLabel: 'Company',
                        ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: _jobTitleController,
                    enabled: !formState.isSubmitting,
                    textCapitalization: TextCapitalization.words,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Job title',
                      hintText: 'Optional',
                    ),
                    onChanged: (_) => notifier.clearFieldError('jobTitle'),
                    validator: (value) =>
                        formState.fieldErrors['jobTitle'] ??
                        validator.validateOptionalText(
                          value,
                          fieldLabel: 'Job title',
                        ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: _cityController,
                    enabled: !formState.isSubmitting,
                    textCapitalization: TextCapitalization.words,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'City',
                      hintText: 'Optional',
                    ),
                    onChanged: (_) => notifier.clearFieldError('city'),
                    validator: (value) =>
                        formState.fieldErrors['city'] ??
                        validator.validateOptionalText(
                          value,
                          fieldLabel: 'City',
                        ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  TextFormField(
                    controller: _countryController,
                    enabled: !formState.isSubmitting,
                    textCapitalization: TextCapitalization.words,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => unawaited(_handleSubmit()),
                    decoration: const InputDecoration(
                      labelText: 'Country',
                      hintText: 'Optional',
                    ),
                    onChanged: (_) => notifier.clearFieldError('country'),
                    validator: (value) =>
                        formState.fieldErrors['country'] ??
                        validator.validateOptionalText(
                          value,
                          fieldLabel: 'Country',
                        ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              FilledButton(
                onPressed: formState.isSubmitting
                    ? null
                    : () => unawaited(_handleSubmit()),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (formState.isSubmitting) ...[
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                    ],
                    Flexible(
                      child: Text(
                        formState.isSubmitting ? 'Saving...' : 'Save',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton(
                onPressed: formState.isSubmitting ? null : _handleCancel,
                child: const Text('Cancel'),
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
          ),
        ),
      ),
    );
  }
}

class _FormSectionCard extends StatelessWidget {
  const _FormSectionCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _FormLoadingView extends StatelessWidget {
  const _FormLoadingView();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Loading contact...',
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
