// iOS (round 4): wxSecretStore on the iOS Keychain, for upstream OrcaCloudServiceAgent's stored login (service
// "OrcaSlicer/Auth"). One generic-password item per service, in this app's own keychain (its default access group),
// readable after the first unlock, on this device only and never synchronized. No other item is read or written.
#import <Foundation/Foundation.h>
#import <Security/Security.h>

#include <string>

#include "wx/secretstore.h"

static NSMutableDictionary *item_query(const wxString &service)
{
    NSString *name = [NSString stringWithUTF8String:service.ToStdString().c_str()] ?: @"";
    return [@{(__bridge id) kSecClass: (__bridge id) kSecClassGenericPassword,
              (__bridge id) kSecAttrService: name,
              (__bridge id) kSecAttrSynchronizable: @NO} mutableCopy];
}

bool wxSecretStore::Save(const wxString &service, const wxString &user, const wxSecretValue &secret)
{
    NSMutableDictionary *query = item_query(service);
    SecItemDelete((__bridge CFDictionaryRef) query);   // Save replaces: one item per service
    query[(__bridge id) kSecAttrAccount] = [NSString stringWithUTF8String:user.ToStdString().c_str()] ?: @"";
    query[(__bridge id) kSecAttrAccessible] = (__bridge id) kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    query[(__bridge id) kSecValueData] = [NSData dataWithBytes:secret.GetData() length:secret.GetSize()];
    return SecItemAdd((__bridge CFDictionaryRef) query, nullptr) == errSecSuccess;
}

bool wxSecretStore::Load(const wxString &service, wxString &user, wxSecretValue &secret) const
{
    NSMutableDictionary *query = item_query(service);
    query[(__bridge id) kSecReturnData] = @YES;
    query[(__bridge id) kSecReturnAttributes] = @YES;
    query[(__bridge id) kSecMatchLimit] = (__bridge id) kSecMatchLimitOne;
    CFTypeRef result = nullptr;
    if (SecItemCopyMatching((__bridge CFDictionaryRef) query, &result) != errSecSuccess || !result) return false;
    NSDictionary *item = (__bridge_transfer NSDictionary *) result;
    NSData *data = item[(__bridge id) kSecValueData];
    if (![data isKindOfClass:[NSData class]]) return false;
    NSString *account = item[(__bridge id) kSecAttrAccount];
    user = wxString(std::string([account isKindOfClass:[NSString class]] ? account.UTF8String : ""));
    secret.m_data.assign(static_cast<const char *>(data.bytes), data.length);
    secret.m_ok = true;
    return true;
}

bool wxSecretStore::Delete(const wxString &service)
{
    return SecItemDelete((__bridge CFDictionaryRef) item_query(service)) == errSecSuccess;
}
