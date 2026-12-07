/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/

#import "DICOMTLS.h"
#import "HorosKeychain.h"
#include <sys/stat.h>

@implementation DICOMTLS

#pragma mark Cipher Suites

+ (NSString*)secureTempDirectory
{
	static NSString *dir = nil;
	@synchronized (self) {
		if (!dir) {
			NSString *base = NSTemporaryDirectory();
			NSString *candidate = [base stringByAppendingPathComponent:[NSString stringWithFormat:@"horos-tls-%d", getpid()]];
			NSDictionary *attrs = @{ NSFilePosixPermissions: @(0700) };
			[[NSFileManager defaultManager] createDirectoryAtPath:candidate withIntermediateDirectories:YES attributes:attrs error:NULL];
			chmod([candidate fileSystemRepresentation], 0700);
			dir = [candidate retain];
		}
	}
	return dir;
}

+ (NSArray*)availableCipherSuites;
{
	/* Modern TLS 1.2+ AEAD ciphersuites (OpenSSL 3.x SECLEVEL=2 / BCP 195 compatible) */
	NSArray *cipherSuites = [NSArray arrayWithObjects:
							 @"TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
							 @"TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
							 @"TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256",
							 @"TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
							 @"TLS_DHE_RSA_WITH_AES_256_GCM_SHA384",
							 @"TLS_DHE_RSA_WITH_AES_128_GCM_SHA256",
							 nil];
	return cipherSuites;
}

+ (NSArray*)defaultCipherSuites;
{
	NSArray *availableCipherSuites = [DICOMTLS availableCipherSuites];
	NSMutableArray *cipherSuites = [NSMutableArray arrayWithCapacity:[availableCipherSuites count]];
	
	for (NSString *suite in availableCipherSuites)
	{
		[cipherSuites addObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"Supported", suite, @"Cipher", nil]];
	}
	
	return [NSArray arrayWithArray:cipherSuites];
}

#pragma mark Keychain Access

static NSMutableString *TLS_PRIVATE_KEY_PASSWORD = nil;

+ (void) eraseKeys
{
    NSString *dir = [DICOMTLS secureTempDirectory];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
}

+ (NSString*) TLS_PRIVATE_KEY_PASSWORD
{
    if( TLS_PRIVATE_KEY_PASSWORD == nil)
    {
        NSString *randomHex = [HorosKeychain randomHexStringOfByteLength:32];
        TLS_PRIVATE_KEY_PASSWORD = [[NSMutableString stringWithString:(randomHex ?: @"")] retain];
    }
    
    return TLS_PRIVATE_KEY_PASSWORD;
}

+ (void)generateCertificateAndKeyForLabel:(NSString*)label withStringID:(NSString*)stringID;
{	
	SecIdentityRef identity = [DDKeychain identityForLabel:label];
	if( identity)
	{
		// identity to certificate
		[DDKeychain KeychainAccessExportCertificateForIdentity:identity toPath:[[DICOMTLS certificatePathForLabel:label] stringByAppendingFormat:@"%@", stringID]];
		// identity to private key
		[DDKeychain KeychainAccessExportPrivateKeyForIdentity:identity toPath:[[DICOMTLS keyPathForLabel:label] stringByAppendingFormat:@"%@", stringID] cryptWithPassword: [DICOMTLS TLS_PRIVATE_KEY_PASSWORD]];
		CFRelease(identity);
	}
}

+ (void)generateCertificateAndKeyForLabel:(NSString*)label;
{
	[DICOMTLS generateCertificateAndKeyForLabel:label withStringID:@""];
}

+ (void)generateCertificateAndKeyForServerAddress:(NSString*)address port:(int)port AETitle:(NSString*)aetitle withStringID:(NSString*)stringID;
{	
	[DICOMTLS generateCertificateAndKeyForLabel:[DICOMTLS uniqueLabelForServerAddress:address port:[NSString stringWithFormat:@"%d",port] AETitle:aetitle] withStringID:stringID];
}

+ (void)generateCertificateAndKeyForServerAddress:(NSString*)address port:(int)port AETitle:(NSString*)aetitle;
{	
	[DICOMTLS generateCertificateAndKeyForServerAddress:address port:port AETitle:aetitle withStringID:@""];
}

+ (NSString*)uniqueLabelForServerAddress:(NSString*)address port:(NSString*)port AETitle:(NSString*)aetitle;
{
	NSMutableString *label = [NSMutableString string];
	[label appendString:TLS_KEYCHAIN_IDENTITY_NAME_CLIENT];
	[label appendString:@"."];
	[label appendString:address];
	[label appendString:@"."];
	[label appendString:port];
	[label appendString:@"."];
	[label appendString:aetitle];
	
	return [NSString stringWithString:label];
}

+ (NSString*)keyPathForLabel:(NSString*)label withStringID:(NSString*)stringID;
{
	return [NSString stringWithFormat:@"%@.%@.%@", TLS_PRIVATE_KEY_FILE, label, stringID];
}

+ (NSString*)keyPathForLabel:(NSString*)label;
{
	return [DICOMTLS keyPathForLabel:label withStringID:@""];
}

+ (NSString*)keyPathForServerAddress:(NSString*)address port:(int)port AETitle:(NSString*)aetitle withStringID:(NSString*)stringID;
{
	return [DICOMTLS keyPathForLabel:[DICOMTLS uniqueLabelForServerAddress:address port:[NSString stringWithFormat:@"%d",port] AETitle:aetitle] withStringID:stringID];
}

+ (NSString*)keyPathForServerAddress:(NSString*)address port:(int)port AETitle:(NSString*)aetitle;
{
	return [DICOMTLS keyPathForServerAddress:address port:port AETitle:aetitle withStringID:@""];
}

+ (NSString*)certificatePathForLabel:(NSString*)label withStringID:(NSString*)stringID;
{
	return [NSString stringWithFormat:@"%@.%@.%@", TLS_CERTIFICATE_FILE, label, stringID];
}

+ (NSString*)certificatePathForLabel:(NSString*)label;
{
	return [DICOMTLS certificatePathForLabel:label withStringID:@""];
}

+ (NSString*)certificatePathForServerAddress:(NSString*)address port:(int)port AETitle:(NSString*)aetitle withStringID:(NSString*)stringID;
{
	return [DICOMTLS certificatePathForLabel:[DICOMTLS uniqueLabelForServerAddress:address port:[NSString stringWithFormat:@"%d",port] AETitle:aetitle] withStringID:stringID];
}

+ (NSString*)certificatePathForServerAddress:(NSString*)address port:(int)port AETitle:(NSString*)aetitle
{
	return [DICOMTLS certificatePathForServerAddress:address port:port AETitle:aetitle withStringID:@""];
}

@end
