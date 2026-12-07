/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)

 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, version 3 of the License.
 ============================================================================*/

#import "HorosKeychain.h"
#import <Security/Security.h>

NSString * const HorosKeychainServiceName    = @"org.horosproject.horos";
NSString * const HorosKeychainErrorDomain    = @"org.horosproject.horos.keychain";
NSString * const HorosKeychainBonjourAccount = @"bonjour.sharing.password";
NSString * const HorosKeychainLegacySentinel = @"__HOROS_KEYCHAIN__";

static NSString * const kLegacyBonjourPasswordKey = @"bonjourPassword";
static NSString * const kLegacyServersKey         = @"SERVERS";
static NSString * const kLegacyWADOPasswordKey    = @"WADOPassword";

@implementation HorosKeychain

#pragma mark - Internal Helpers

+ (NSMutableDictionary *)baseQueryForAccount:(NSString *)account
{
    NSMutableDictionary *query = [NSMutableDictionary dictionaryWithCapacity:5];
    query[(__bridge id)kSecClass]       = (__bridge id)kSecClassGenericPassword;
    query[(__bridge id)kSecAttrService] = HorosKeychainServiceName;
    query[(__bridge id)kSecAttrAccount] = account;
    return query;
}

+ (NSError *)errorForOSStatus:(OSStatus)status operation:(NSString *)operation
{
    NSString *message = nil;
    CFStringRef cfMsg = SecCopyErrorMessageString(status, NULL);
    if (cfMsg != NULL) {
        message = [NSString stringWithString:(__bridge NSString *)cfMsg];
        CFRelease(cfMsg);
    } else {
        message = [NSString stringWithFormat:@"Keychain %@ failed (OSStatus %d)", operation, (int)status];
    }
    return [NSError errorWithDomain:HorosKeychainErrorDomain
                               code:(NSInteger)status
                           userInfo:@{ NSLocalizedDescriptionKey: message }];
}

#pragma mark - Generic Password API

+ (BOOL)setPassword:(NSString *)password
         forAccount:(NSString *)account
              error:(NSError **)error
{
    if (account.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:HorosKeychainErrorDomain
                                         code:errSecParam
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Keychain account must not be empty" }];
        }
        return NO;
    }

    if (password.length == 0) {
        return [self deletePasswordForAccount:account error:error];
    }

    NSData *secretData = [password dataUsingEncoding:NSUTF8StringEncoding];
    if (!secretData) {
        if (error) {
            *error = [NSError errorWithDomain:HorosKeychainErrorDomain
                                         code:errSecParam
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Unable to encode password as UTF-8" }];
        }
        return NO;
    }

    NSMutableDictionary *query = [self baseQueryForAccount:account];
    NSDictionary *updateAttrs = @{
        (__bridge id)kSecValueData: secretData,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    };

    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)updateAttrs);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *addQuery = [self baseQueryForAccount:account];
        addQuery[(__bridge id)kSecValueData]      = secretData;
        addQuery[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
        status = SecItemAdd((__bridge CFDictionaryRef)addQuery, NULL);
    }

    if (status != errSecSuccess) {
        if (error) {
            *error = [self errorForOSStatus:status operation:@"setPassword"];
        }
        return NO;
    }

    return YES;
}

+ (NSString *)passwordForAccount:(NSString *)account
                           error:(NSError **)error
{
    if (account.length == 0) {
        return nil;
    }

    NSMutableDictionary *query = [self baseQueryForAccount:account];
    query[(__bridge id)kSecReturnData]  = @YES;
    query[(__bridge id)kSecMatchLimit]  = (__bridge id)kSecMatchLimitOne;

    CFTypeRef resultRef = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &resultRef);
    if (status == errSecItemNotFound) {
        return nil;
    }

    if (status != errSecSuccess) {
        if (error) {
            *error = [self errorForOSStatus:status operation:@"passwordForAccount"];
        }
        return nil;
    }

    NSString *password = nil;
    if (resultRef != NULL) {
        if (CFGetTypeID(resultRef) == CFDataGetTypeID()) {
            NSData *data = (__bridge NSData *)resultRef;
            password = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
#if !__has_feature(objc_arc)
            [password autorelease];
#endif
        }
        CFRelease(resultRef);
    }

    return password;
}

+ (BOOL)deletePasswordForAccount:(NSString *)account
                           error:(NSError **)error
{
    if (account.length == 0) {
        return YES;
    }

    NSMutableDictionary *query = [self baseQueryForAccount:account];
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
    if (status != errSecSuccess && status != errSecItemNotFound) {
        if (error) {
            *error = [self errorForOSStatus:status operation:@"deletePassword"];
        }
        return NO;
    }

    return YES;
}

#pragma mark - Bonjour Database Sharing Password

+ (NSString *)bonjourSharingPassword
{
    NSString *password = [self passwordForAccount:HorosKeychainBonjourAccount error:NULL];
    if (password.length > 0) {
        return password;
    }

    // Fallback for callers invoked before startup migration ran.
    NSString *legacy = [[NSUserDefaults standardUserDefaults] stringForKey:kLegacyBonjourPasswordKey];
    if (legacy.length > 0 && ![legacy isEqualToString:HorosKeychainLegacySentinel]) {
        if ([self setPassword:legacy forAccount:HorosKeychainBonjourAccount error:NULL]) {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:kLegacyBonjourPasswordKey];
            [[NSUserDefaults standardUserDefaults] synchronize];
        }
        return legacy;
    }

    return nil;
}

+ (BOOL)setBonjourSharingPassword:(NSString *)password
{
    // Always remove any legacy plaintext copy from NSUserDefaults.
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kLegacyBonjourPasswordKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    return [self setPassword:password forAccount:HorosKeychainBonjourAccount error:NULL];
}

+ (void)migrateBonjourPasswordFromUserDefaultsIfNeeded
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *legacy = [defaults stringForKey:kLegacyBonjourPasswordKey];
    if (legacy.length > 0 && ![legacy isEqualToString:HorosKeychainLegacySentinel]) {
        NSError *err = nil;
        if ([self setPassword:legacy forAccount:HorosKeychainBonjourAccount error:&err]) {
            [defaults removeObjectForKey:kLegacyBonjourPasswordKey];
            [defaults synchronize];
        } else {
            NSLog(@"HorosKeychain: Failed to migrate Bonjour password: %@", err);
        }
    }
}

#pragma mark - WADO & DICOM Node Secrets

+ (NSString *)wadoAccountForServerDictionary:(NSDictionary *)server
{
    NSString *address  = [server objectForKey:@"Address"] ?: @"";
    NSString *aetitle  = [server objectForKey:@"AETitle"] ?: @"";
    NSString *wadoPort = [[server objectForKey:@"WADOPort"] description] ?: @"";
    NSString *username = [server objectForKey:@"WADOUsername"] ?: @"";
    return [NSString stringWithFormat:@"wado:%@@%@:%@/%@", aetitle, address, wadoPort, username];
}

+ (NSString *)wadoPasswordForServerDictionary:(NSDictionary *)server
{
    if (![server isKindOfClass:[NSDictionary class]]) {
        return nil;
    }

    NSString *account = [self wadoAccountForServerDictionary:server];
    NSString *password = [self passwordForAccount:account error:NULL];
    if (password.length > 0) {
        return password;
    }

    // Legacy fallback if dictionary still holds an unmigrated plaintext password.
    NSString *legacy = [server objectForKey:kLegacyWADOPasswordKey];
    if ([legacy isKindOfClass:[NSString class]] &&
        legacy.length > 0 &&
        ![legacy isEqualToString:HorosKeychainLegacySentinel]) {
        return legacy;
    }

    return nil;
}

+ (BOOL)setWadoPassword:(NSString *)password
    forServerDictionary:(NSDictionary *)server
{
    if (![server isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSString *account = [self wadoAccountForServerDictionary:server];
    return [self setPassword:password forAccount:account error:NULL];
}

+ (void)deleteWadoPasswordForServerDictionary:(NSDictionary *)server
{
    if (![server isKindOfClass:[NSDictionary class]]) {
        return;
    }
    NSString *account = [self wadoAccountForServerDictionary:server];
    [self deletePasswordForAccount:account error:NULL];
}

+ (void)migrateServerPasswordsFromUserDefaultsIfNeeded
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray *servers = [defaults arrayForKey:kLegacyServersKey];
    if (![servers isKindOfClass:[NSArray class]] || servers.count == 0) {
        return;
    }

    BOOL modified = NO;
    NSMutableArray *sanitizedServers = [NSMutableArray arrayWithCapacity:servers.count];

    for (id item in servers) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            [sanitizedServers addObject:item];
            continue;
        }

        NSMutableDictionary *mutableServer = [NSMutableDictionary dictionaryWithDictionary:(NSDictionary *)item];
        NSString *legacyWadoPass = [mutableServer objectForKey:kLegacyWADOPasswordKey];
        if ([legacyWadoPass isKindOfClass:[NSString class]] &&
            legacyWadoPass.length > 0 &&
            ![legacyWadoPass isEqualToString:HorosKeychainLegacySentinel]) {
            NSError *err = nil;
            NSString *account = [self wadoAccountForServerDictionary:mutableServer];
            if ([self setPassword:legacyWadoPass forAccount:account error:&err]) {
                [mutableServer removeObjectForKey:kLegacyWADOPasswordKey];
                modified = YES;
            } else {
                NSLog(@"HorosKeychain: Failed to migrate WADO password for %@: %@", account, err);
            }
        }
        [sanitizedServers addObject:mutableServer];
    }

    if (modified) {
        [defaults setObject:sanitizedServers forKey:kLegacyServersKey];
        [defaults synchronize];
    }
}

#pragma mark - Startup Migration

+ (void)migrateAllLegacySecretsFromUserDefaults
{
    [self migrateBonjourPasswordFromUserDefaultsIfNeeded];
    [self migrateServerPasswordsFromUserDefaultsIfNeeded];
}

#pragma mark - CSPRNG Helpers (SecRandomCopyBytes)

+ (NSData *)randomDataOfLength:(NSUInteger)length
{
    if (length == 0) {
        return [NSData data];
    }
    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (!data) {
        return nil;
    }
    int status = SecRandomCopyBytes(kSecRandomDefault, length, data.mutableBytes);
    if (status != errSecSuccess) {
        NSLog(@"HorosKeychain: SecRandomCopyBytes failed with status %d", status);
        return nil;
    }
    return data;
}

+ (NSString *)randomHexStringOfByteLength:(NSUInteger)byteLength
{
    NSData *data = [self randomDataOfLength:byteLength];
    if (!data) {
        return nil;
    }
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:byteLength * 2];
    for (NSUInteger i = 0; i < byteLength; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    return hex;
}

@end
