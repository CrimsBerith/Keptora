#!/usr/bin/env python3
from pathlib import Path
import json
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
path = ROOT / 'AppStore' / 'app_store_metadata.json'
# The real App Review contact is personal data and must not be committed to this
# public repository. It lives in an untracked, git-ignored local file; the committed
# metadata keeps the placeholders from review_contact.example.json.
LOCAL_REVIEW_CONTACT = ROOT / 'AppStore' / 'review_contact.local.json'
REVIEW_CONTACT_PLACEHOLDERS = {
    'first_name': 'REVIEW_CONTACT_FIRST_NAME',
    'last_name': 'REVIEW_CONTACT_LAST_NAME',
    'phone': '+00 000 000 00 00',
}
MINIMUM_MARKETING_VERSION = (1, 0, 0)
# --release: fail unless the local review contact holds real values.
REQUIRE_REAL_REVIEW_CONTACT = '--release' in sys.argv
data = json.loads(path.read_text(encoding='utf-8'))
errors = []


def semantic_version(value):
    match = re.fullmatch(r'(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)', str(value))
    return tuple(int(part) for part in match.groups()) if match else None


def load_review_contact():
    """Committed placeholders, overridden by the untracked local file when present."""
    contact = dict(data.get('review_contact', {}))
    if LOCAL_REVIEW_CONTACT.exists():
        contact.update(json.loads(LOCAL_REVIEW_CONTACT.read_text(encoding='utf-8')))
    return contact


release = data.get('release', {})
version = semantic_version(release.get('marketing_version'))
if version is None or version < MINIMUM_MARKETING_VERSION:
    errors.append('release marketing version must be a semantic version X.Y.Z at or above '
                  + '.'.join(map(str, MINIMUM_MARKETING_VERSION)))
build_number = str(release.get('build_number', ''))
if not build_number.isascii() or not build_number.isdigit() or int(build_number) < 1:
    errors.append('release build number must be a positive integer')
if release.get('release_mode') not in {'manual', 'automatic'}:
    errors.append('release mode must be manual or automatic')
if release.get('minimum_macos') != '13.0':
    errors.append('minimum macOS must be 13.0')
if release.get('minimum_ios') != '17.0':
    errors.append('minimum iOS must be 17.0')
if set(release.get('platforms', [])) != {'macOS', 'iPhone'}:
    errors.append('platforms must be macOS and iPhone')
if release.get('iap_family_sharing') is not False:
    errors.append('IAP Family Sharing must be disabled for 1.0.0')

name = data['app']['name']
if not (2 <= len(name) <= 30):
    errors.append(f'App name length {len(name)} outside 2...30')

for locale, item in data['localizations'].items():
    subtitle = item['subtitle']
    promo = item['promotional_text']
    description = item['description']
    keywords = item['keywords']
    keyword_bytes = len(keywords.encode('utf-8'))
    if len(subtitle) > 30:
        errors.append(f'{locale} subtitle has {len(subtitle)} characters')
    if len(promo) > 170:
        errors.append(f'{locale} promotional text has {len(promo)} characters')
    if len(description) > 4000:
        errors.append(f'{locale} description has {len(description)} characters')
    if keyword_bytes > 100:
        errors.append(f'{locale} keywords use {keyword_bytes} UTF-8 bytes')
    if '\n' in keywords:
        errors.append(f'{locale} keywords must be a one-line comma-separated value')

for key, url in data['urls'].items():
    if not url.startswith('https://'):
        errors.append(f'{key} must use HTTPS')
    if 'REPLACE-' in url:
        print(f'WARNING: placeholder URL remains: {key}')

committed_contact = data.get('review_contact', {})
for field in ('first_name', 'last_name', 'email', 'phone'):
    if not str(committed_contact.get(field, '')).strip():
        errors.append(f'review_contact.{field} must be present (placeholder allowed)')
for field, placeholder in REVIEW_CONTACT_PLACEHOLDERS.items():
    if committed_contact.get(field) != placeholder:
        errors.append(f'review_contact.{field} must stay the committed placeholder; '
                      f'put the real value in {LOCAL_REVIEW_CONTACT.relative_to(ROOT)}')
contact = load_review_contact()
if '@' not in str(contact.get('email', '')):
    errors.append('review contact email must be an email address')
phone_digits = re.sub(r'[\s()-]', '', str(contact.get('phone', '')))
if not re.fullmatch(r'\+\d{7,15}', phone_digits):
    errors.append('review contact phone must be in international format (+ and 7-15 digits)')
contact_is_placeholder = any(contact.get(field) == placeholder
                             for field, placeholder in REVIEW_CONTACT_PLACEHOLDERS.items())
if contact_is_placeholder:
    message = (f'review contact uses placeholders; copy AppStore/review_contact.example.json to '
               f'{LOCAL_REVIEW_CONTACT.relative_to(ROOT)} and fill in the real contact')
    if REQUIRE_REAL_REVIEW_CONTACT:
        errors.append(message)
    else:
        print('WARNING:', message)
else:
    print(f'Review contact: real values loaded from {LOCAL_REVIEW_CONTACT.relative_to(ROOT)} (not printed)')

print(f'Name: {len(name)} chars')
for locale, item in data['localizations'].items():
    print(
        f"{locale}: subtitle={len(item['subtitle'])}, "
        f"promo={len(item['promotional_text'])}, "
        f"description={len(item['description'])}, "
        f"keyword_bytes={len(item['keywords'].encode('utf-8'))}"
    )

if errors:
    for error in errors:
        print('ERROR:', error)
    sys.exit(1)
print('PASS: App Store metadata length, version, review contact and URL-scheme checks')
