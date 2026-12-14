import 'package:flutter/material.dart';

import '../../core/models/country_resources.dart';
import '../../core/theme/app_theme.dart';
import 'profile_controller.dart';

/// Lets the person say where they are based, which decides the local emergency
/// number and listening line shown in Support. Shared by onboarding and
/// Settings; the choice is saved as soon as it is made.
class CountryPicker extends StatefulWidget {
  const CountryPicker({required this.controller, super.key});

  final ProfileController controller;

  @override
  State<CountryPicker> createState() => _CountryPickerState();
}

class _CountryPickerState extends State<CountryPicker> {
  late final TextEditingController _customNumber = TextEditingController(
    text: widget.controller.profile.customEmergencyNumber ?? '',
  );

  @override
  void dispose() {
    _customNumber.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final selected = widget.controller.profile.countryCode;
        final savedCustom = widget.controller.profile.customEmergencyNumber;
        if (_customNumber.text.trim() != (savedCustom ?? '') &&
            !FocusScope.of(context).hasFocus) {
          _customNumber.text = savedCustom ?? '';
        }
        return Column(
          children: [
            for (final country in CountryResources.all) ...[
              _CountryTile(
                key: ValueKey('country-${country.code}'),
                country: country,
                customNumber: country.code == CountryResources.other.code
                    ? savedCustom
                    : null,
                selected: country.code == selected,
                onTap: () => widget.controller.setCountry(country.code),
                extra:
                    country.code == CountryResources.other.code &&
                        selected == CountryResources.other.code
                    ? Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: TextField(
                          key: const ValueKey('country-custom-emergency'),
                          controller: _customNumber,
                          keyboardType: TextInputType.phone,
                          textInputAction: TextInputAction.done,
                          maxLength: 16,
                          onChanged: widget.controller.setCustomEmergencyNumber,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Your local emergency number (e.g. 911, 112)',
                            counterText: '',
                            filled: true,
                            fillColor: Colors.white,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Color(0xFFEBDCC0),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Color(0xFFEBDCC0),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: AppColors.amber,
                                width: 1.6,
                              ),
                            ),
                          ),
                        ),
                      )
                    : null,
              ),
              const SizedBox(height: 8),
            ],
          ],
        );
      },
    );
  }
}

class _CountryTile extends StatelessWidget {
  const _CountryTile({
    required this.country,
    required this.selected,
    required this.onTap,
    this.customNumber,
    this.extra,
    super.key,
  });

  final CountryResources country;
  final String? customNumber;
  final bool selected;
  final VoidCallback onTap;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    final detail = country.emergencyNumber != null
        ? 'Emergency number ${country.emergencyNumber}'
        : (customNumber != null && customNumber!.isNotEmpty)
        ? 'Local emergency number $customNumber'
        : 'Enter your local emergency number';
    return Semantics(
      button: true,
      selected: selected,
      label: '${country.name}. $detail',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFFFFF1D6) : Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: selected
                    ? const Color(0xFFFFB534)
                    : const Color(0xFFF2ECDD),
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: selected ? AppColors.amber : AppColors.mutedInk,
                      size: 22,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            country.name,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: AppColors.ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            detail,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.mutedInk,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                ?extra,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
