/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)

 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, version 3 of the License.
 ============================================================================*/

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const HorosKeychainServiceName;
extern NSString * const HorosKeychainErrorDomain;
extern NSString * const HorosKeychainBonjourAccount;
extern NSString * const HorosKeychainLegacySentinel;

/**
 * Modern Security.framework Keychain wrapper for Horos secrets.
 *
 * Replaces plaintext NSUserDefaults storage for:
 *  - Bonjour Database Sharing password ("bonjourPassword")
 *  - DICOM / WADO server passwords ("WADOPassword" inside "SERVERS")
 *  - Optional DICOM node TLS key passphrases
 *
 * Compatible with both Manual Retain-Release (MRC) and ARC builds.
 */
@interface HorosKeychain : NSObject

#pragma mark - Generic Password API

+ (BOOL)setPassword:(nullable NSString *)password
         forAccount:(NSString *)account
              error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSString *)passwordForAccount:(NSString *)account
                                    error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)deletePasswordForAccount:(NSString *)account
                           error:(NSError * _Nullable * _Nullable)error;

#pragma mark - Bonjour Database Sharing Password

+ (nullable NSString *)bonjourSharingPassword;
+ (BOOL)setBonjourSharingPassword:(nullable NSString *)password;
+ (void)migrateBonjourPasswordFromUserDefaultsIfNeeded;

#pragma mark - WADO & DICOM Node Secrets

+ (NSString *)wadoAccountForServerDictionary:(NSDictionary *)server;
+ (nullable NSString *)wadoPasswordForServerDictionary:(NSDictionary *)server;
+ (BOOL)setWadoPassword:(nullable NSString *)password
    forServerDictionary:(NSDictionary *)server;
+ (void)deleteWadoPasswordForServerDictionary:(NSDictionary *)server;
+ (void)migrateServerPasswordsFromUserDefaultsIfNeeded;

#pragma mark - Startup Migration

+ (void)migrateAllLegacySecretsFromUserDefaults;

#pragma mark - CSPRNG Helpers (SecRandomCopyBytes)

+ (nullable NSData *)randomDataOfLength:(NSUInteger)length;
+ (nullable NSString *)randomHexStringOfByteLength:(NSUInteger)byteLength;

@end

NS_ASSUME_NONNULL_END
