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

#import "OSIWindowController.h"
#import "ToolbarPanel.h"
#import "ThumbnailsListPanel.h"
#import "NavigatorView.h"
#import "NavigatorWindowController.h"
#import "AppController.h"
#import "ViewerController.h"
#import "BrowserController.h"
#import "Notifications.h"
#import <Carbon/Carbon.h>
#import "DCMPix.h"
#import "DicomStudy.h"
#import "DicomSeries.h"
#import "DicomImage.h"
#import "DicomDatabase.h"
#import "N2Debug.h"

static	BOOL dontEnterMagneticFunctions = NO;
static	BOOL dontWindowDidChangeScreen = NO;
extern  BOOL USETOOLBARPANEL;
extern  ToolbarPanelController  *toolbarPanel[10];
extern int delayedTileWindows;

static BOOL protectedReentryWindowDidResize = NO;

@implementation OSIWindowController

- (void)windowDidLoad {
    [super windowDidLoad];
    
}

@synthesize database = _database;

-(void)setDatabase:(DicomDatabase*)database {
	if (database != _database) {
		if (_database) {
			[[NSNotificationCenter defaultCenter] removeObserver:self name:OsirixAddToDBNotification object:_database];
			[[NSNotificationCenter defaultCenter] removeObserver:self name:OsirixDatabaseObjectsMayBecomeUnavailableNotification object:_database];
			[[NSNotificationCenter defaultCenter] removeObserver:self name:NSManagedObjectContextObjectsDidChangeNotification object:_database.managedObjectContext];
            
            [_database release];
            _database = nil;
		}
		
		_database = [database retain];
		
		if (_database) {
			[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(observeDatabaseAddNotification:) name:OsirixAddToDBNotification object:_database];
			[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(observeDatabaseObjectsMayFaultNotification:) name:OsirixDatabaseObjectsMayBecomeUnavailableNotification object:_database];
			[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(observeManagedObjectContextObjectsDidChangeNotification:) name:NSManagedObjectContextObjectsDidChangeNotification object:_database.managedObjectContext];
		}
	}
}

-(void)refreshDatabase:(NSArray*)newImages {
}

-(void)observeDatabaseAddNotification:(NSNotification*)notification {
	[self refreshDatabase:[[notification userInfo] objectForKey:OsirixAddToDBNotificationImagesArray]];
}

-(void)observeManagedObjectContextObjectsDidChangeNotification:(NSNotification*)notification {
}

-(void)observeDatabaseObjectsMayFaultNotification:(NSNotification*)notification {
	[self close];
}

#pragma mark-
#pragma mark Magnetic Windows & Tiling

#ifndef OSIRIX_LIGHT
- (IBAction) paste:(id) sender;
{
	if( [[self pixList] count])
	{
		DCMPix *pix = [[self pixList] lastObject];
		
		if( [pix seriesObj])
			[[BrowserController currentBrowser] selectThisStudy: [[pix seriesObj] valueForKey: @"study"]];
		
		[[BrowserController currentBrowser] pasteImageForSourceFile: [pix srcFile]];
	}
}
#endif

- (void) setMagnetic:(BOOL) a
{
	magneticWindowActivated = a;
}

- (BOOL) magnetic
{
	return magneticWindowActivated;
}

+ (void) setDontEnterMagneticFunctions:(BOOL) a
{
	dontEnterMagneticFunctions = a;
}

+ (BOOL) dontWindowDidChangeScreen
{
	return dontWindowDidChangeScreen;
}

+ (void) setDontEnterWindowDidChangeScreen:(BOOL) a
{
	dontWindowDidChangeScreen = a;
}

- (void) windowDidResize:(NSNotification *)aNotification
{
	if( protectedReentryWindowDidResize) return;
	
	protectedReentryWindowDidResize = YES;
	if( magneticWindowActivated)
	{
		if( dontEnterMagneticFunctions == NO && GetCurrentButtonState() != 0)
		{
			if( [[NSUserDefaults standardUserDefaults] boolForKey:@"MagneticWindows"])
			{
				NSEnumerator	*e;
				NSWindow		*theWindow, *window;
				NSValue			*value;
				NSRect			frame, myFrame;
				
				theWindow = [aNotification object];
				myFrame = [theWindow frame];
				
				float gravityX = 30;
				float gravityY = 30;
				
				if ([[NSApp currentEvent] modifierFlags] & NSAlternateKeyMask)
				{
					protectedReentryWindowDidResize = NO;
					return;
				}
				
				NSMutableArray	*rects = [NSMutableArray array];
				
				// Add the viewers
				e = [[NSApp windows] objectEnumerator];
				while (window = [e nextObject])
				{
					if (window != theWindow && [window isVisible] && [[window windowController] isKindOfClass: [OSIWindowController class]] && [window.screen isEqualTo: theWindow.screen])
					{
						if( [[window windowController] magnetic])
							[rects addObject: [NSValue valueWithRect: [window frame]]];
					}
				}
				
				// Add the current screen ONLY
	//			e = [[NSScreen screens] objectEnumerator];
	//			while (screen = [e nextObject])
				{
					NSRect frame = [AppController usefullRectForScreen: [[self window] screen]];
                    
					frame = [NavigatorView adjustIfScreenAreaIf4DNavigator: frame];
					[rects addObject: [NSValue valueWithRect: frame]];
				}
				
				NSRect	dstFrame = myFrame;
				
				for (value in rects)
				{
					frame = [value rectValue];
					
					/* horizontal magnet */
					if (fabs(NSMinX(frame) - NSMaxX(myFrame)) <= gravityX)	// LEFT
					{
						gravityX = fabs(NSMinX(frame) - NSMaxX(myFrame));
						dstFrame.size.width = frame.origin.x - myFrame.origin.x;
					}
					
					/* vertical magnet */
					if (fabs(NSMinY(frame) - NSMinY(myFrame)) <= gravityY)	//TOP
					{
						gravityY = fabs(NSMinY(frame) - NSMinY(myFrame));
						
						NSRect	previous = dstFrame;
						dstFrame.origin.y = frame.origin.y;
						dstFrame.size.height = dstFrame.size.height - (dstFrame.origin.y - previous.origin.y);
					}
				}
				
				for (value in rects)
				{
					if (fabs(NSMaxX(frame) - NSMaxX(myFrame)) <= gravityX)	//RIGHT
					{
						gravityX = fabs(NSMaxX(frame) - NSMaxX(myFrame));
						dstFrame.size.width = frame.origin.x + frame.size.width - myFrame.origin.x;
					}
				
					if (fabs(NSMaxY(frame) - NSMinY(myFrame)) <= gravityY)	// BOTTOM
					{
						gravityY = fabs(NSMaxY(frame) - NSMinY(myFrame));
						
						NSRect	previous = dstFrame;
						dstFrame.origin.y = frame.origin.y + frame.size.height;
						dstFrame.size.height = dstFrame.size.height - (dstFrame.origin.y - previous.origin.y);
					}
				}
				
				dontEnterMagneticFunctions = YES;
				[theWindow setFrame:dstFrame display:YES];
				dontEnterMagneticFunctions = NO;
			}
			
			if( [self isKindOfClass: [ViewerController class]])
			{
				if( [aNotification object] == [self window])
				{
                    ViewerController *vv = (ViewerController*) self;
					[vv showCurrentThumbnail: self];
				}
			}
			
			if ([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask)
			{
				// Apply the same size to all displayed windows
				
				NSArray	*viewers = [ViewerController getDisplayed2DViewers];
				
				for( id loopItem in viewers)
				{
					if( loopItem != self)
					{
						NSWindow *theWindow = [loopItem window];
						
						NSRect dstFrame = [theWindow frame];
						
						dstFrame.size = [[self window] frame].size;
						
						dstFrame.origin.y -= dstFrame.size.height - [theWindow frame].size.height;
						
						dontEnterMagneticFunctions = YES;
						[theWindow setFrame: dstFrame display:YES];
						dontEnterMagneticFunctions = NO;
					}
				}
			}
		}
		else
		{
			NSRect dstFrame = [[self window] frame];
			NSRect visibleRect = [AppController usefullRectForScreen: self.window.screen];
            
            if( dstFrame.size.height >= visibleRect.size.height)
                dstFrame.size.height = visibleRect.size.height;
            
            if( dstFrame.size.width >= visibleRect.size.width)
                dstFrame.size.width = visibleRect.size.width;
			
			if( dstFrame.size.height < [[self window] contentMinSize].height) dstFrame.size.height = [[self window] contentMinSize].height;
			if( dstFrame.size.width < [[self window] contentMinSize].width) dstFrame.size.width = [[self window] contentMinSize].width;
			
			
			dstFrame = [NavigatorView adjustIfScreenAreaIf4DNavigator: dstFrame];
			
			if( NSEqualRects( dstFrame, [[self window] frame]) == NO)
				[[self window] setFrame: dstFrame display:YES];
		}
		
        if( [[NSUserDefaults standardUserDefaults] boolForKey: @"UseFloatingThumbnailsList"] == NO)
        {
            if( [self isKindOfClass: [ViewerController class]])
                [(ViewerController*)self showCurrentThumbnail: self];
        }
	}
	
	protectedReentryWindowDidResize = NO;
}

- (void) autoHideMatrix
{
}

- (void) syncThumbnails
{
}

- (void) refreshToolbar
{
}

- (id) imageView
{
	return nil;
}

- (void) propagateSettings
{
}

- (NSArray*) fileList
{
	return nil;
}

- (void)setWindowFrame:(NSRect)rect showWindow:(BOOL) showWindow animate: (BOOL) animate
{
	[[self window] setFrame: rect display: NO];
}

- (BOOL) windowWillClose
{
	return NO;
}

- (void)windowWillMove:(NSNotification *)notification
{
	if( magneticWindowActivated)
	{
		windowIsMovedByTheUserO = NO;
		
		if( dontEnterMagneticFunctions == NO)
		{
			savedWindowsFrameO = [[self window] frame];
			
			if( GetCurrentButtonState()) windowIsMovedByTheUserO = YES;
		}
	}
}

- (void)windowDidMove:(NSNotification *)notification
{
	if( magneticWindowActivated)
	{
		if(/*!Button() && */windowIsMovedByTheUserO == YES && dontEnterMagneticFunctions == NO && [[NSUserDefaults standardUserDefaults] boolForKey:@"MagneticWindows"] && NSIsEmptyRect( savedWindowsFrameO) == NO)
		{
			if( GetCurrentButtonState() == 0) windowIsMovedByTheUserO = NO;
			
			NSEnumerator	*e;
			NSWindow		*theWindow, *window;
			NSRect			frame, myFrame, dstFrame;
			NSValue			*value;
			
			theWindow = [self window];
			myFrame = [theWindow frame];
			
			float gravityX = myFrame.size.width/4;
			float gravityY = myFrame.size.height/4;
			
			if ([[NSApp currentEvent] modifierFlags] & NSAlternateKeyMask) return;
			
			NSMutableArray	*rects = [NSMutableArray array];
			
			// Add the viewers
			e = [[NSApp windows] objectEnumerator];
			while (window = [e nextObject])
			{
				if (window != theWindow && [window isVisible] && [[window windowController] isKindOfClass: [OSIWindowController class]] && [window.screen isEqualTo: theWindow.screen])
				{
					if( [[window windowController] magnetic])
						[rects addObject: [NSValue valueWithRect: [window frame]]];
				}
			}
			
			// Add the current screen ONLY
	//		e = [[NSScreen screens] objectEnumerator];
	//		while (screen = [e nextObject])
			{
				NSRect frame = [AppController usefullRectForScreen: [[self window] screen]];
                
				frame = [NavigatorView adjustIfScreenAreaIf4DNavigator: frame];
				
				[rects addObject: [NSValue valueWithRect: frame]];
			}
			
			dstFrame = myFrame;
			
			for (value in rects)
			{
				frame = [value rectValue];
				
				/* horizontal magnet */
				if (fabs(NSMinX(frame) - NSMinX(myFrame)) <= gravityX)
				{
					gravityX = fabs(NSMinX(frame) - NSMinX(myFrame));
					dstFrame.origin.x = frame.origin.x;
				}
				if (fabs(NSMinX(frame) - NSMaxX(myFrame)) <= gravityX)
				{
					gravityX = fabs(NSMinX(frame) - NSMaxX(myFrame));
					dstFrame.origin.x = myFrame.origin.x + NSMinX(frame) - NSMaxX(myFrame);
				}
				if (fabs(NSMaxX(frame) - NSMinX(myFrame)) <= gravityX)
				{
					gravityX = fabs(NSMaxX(frame) - NSMinX(myFrame));
					dstFrame.origin.x = NSMaxX(frame);
				}
				if (fabs(NSMaxX(frame) - NSMaxX(myFrame)) <= gravityX)
				{
					gravityX = fabs(NSMaxX(frame) - NSMaxX(myFrame));
					dstFrame.origin.x = myFrame.origin.x + NSMaxX(frame) - NSMaxX(myFrame);
				}
				
				/* vertical magnet */
				if (fabs(NSMinY(frame) - NSMinY(myFrame)) <= gravityY)
				{
					gravityY = fabs(NSMinY(frame) - NSMinY(myFrame));
					dstFrame.origin.y = frame.origin.y;
				}
				if (fabs(NSMinY(frame) - NSMaxY(myFrame)) <= gravityY)
				{
					gravityY = fabs(NSMinY(frame) - NSMaxY(myFrame));
					dstFrame.origin.y = myFrame.origin.y + NSMinY(frame) - NSMaxY(myFrame);
				}
				if (fabs(NSMaxY(frame) - NSMinY(myFrame)) <= gravityY)
				{
					gravityY = fabs(NSMaxY(frame) - NSMinY(myFrame));
					dstFrame.origin.y = NSMaxY(frame);
				}
				if (fabs(NSMaxY(frame) - NSMaxY(myFrame)) <= gravityY)
				{
					gravityY = fabs(NSMaxY(frame) - NSMaxY(myFrame));
					dstFrame.origin.y = myFrame.origin.y + NSMaxY(frame) - NSMaxY(myFrame);
				}
			}
			myFrame = dstFrame;
			
			dontEnterMagneticFunctions = YES;
			[AppController resizeWindowWithAnimation: theWindow newSize: myFrame];
			dontEnterMagneticFunctions = NO;
			
			if( [self isKindOfClass: [ViewerController class]])
				[(ViewerController*) self updateNavigator];
			
			// Is the Origin identical? If yes, switch both windows
			e = [[NSApp windows] objectEnumerator];
			while (window = [e nextObject])
			{
				if (window != theWindow && [window isVisible] && [[window windowController] isKindOfClass: [OSIWindowController class]])
				{
					if( [[window windowController] magnetic])
					{
						frame = [window frame];
						
						if( fabs( frame.origin.x - myFrame.origin.x) < 30 && fabs( NSMaxY( frame) - NSMaxY( myFrame)) < 30)
						{
							dontEnterMagneticFunctions = YES;
							
							[window orderWindow: NSWindowBelow relativeTo: [theWindow windowNumber]];
							[AppController resizeWindowWithAnimation: window newSize: savedWindowsFrameO];
							
							savedWindowsFrameO = frame;
							
							[AppController resizeWindowWithAnimation: theWindow newSize: frame];
							
							dontEnterMagneticFunctions = NO;
							
                            if( [self isKindOfClass: [ViewerController class]])
                                [theWindow.windowController windowDidChangeScreen:[NSNotification notificationWithName:NSWindowDidChangeScreenNotification object:theWindow]];
                            
		//					[window makeKeyAndOrderFront: self];
		//					[theWindow makeKeyAndOrderFront: self];
                            
							return;
						}
					}
				}
			}
		}
	}
}

- (void) dealloc
{
    NSLog(@"OSIWindowController released");
    
    self.database = nil;
    
    [NSObject cancelPreviousPerformRequestsWithTarget: self];
    
    [[NSNotificationCenter defaultCenter] removeObserver: self];
    
	[super dealloc];
}

- (void) windowWillCloseNotification: (NSNotification*) notification
{
	if( [notification object] == [self window] && [[NSUserDefaults standardUserDefaults] boolForKey: @"AUTOTILING"] == YES && magneticWindowActivated == YES)
	{
		if( delayedTileWindows)
			[NSObject cancelPreviousPerformRequestsWithTarget: [AppController sharedAppController] selector:@selector(tileWindows:) object:nil];
		delayedTileWindows = YES;
		[[AppController sharedAppController] performSelector: @selector(tileWindows:) withObject:nil afterDelay: 0.3];
	}
}

#pragma mark-
#pragma mark Misc

- (short) orthogonalOrientation
{
	return 0;
}

- (BOOL) isEverythingLoaded
{
	return YES;
}

- (void) updateAutoAdjustPrinting: (id) sender
{

}

- (ViewerController*) registeredViewer
{
	return nil;
}

#ifndef OSIRIX_LIGHT
- (IBAction)querySelectedStudy: (id)sender
{
	[[BrowserController currentBrowser] querySelectedStudy: self];
}
#endif

- (id)initWithWindowNibName:(NSString *)windowNibName
{
	if (self = [super initWithWindowNibName:(NSString *)windowNibName])
	{
        [[NSNotificationCenter defaultCenter] addObserver: self selector: @selector(windowWillCloseNotification:) name: NSWindowWillCloseNotification object: nil];
	}

    // Override toolbar style
    self.window.toolbarStyle = NSWindowToolbarStyleExpanded;

	return self;
}

- (BOOL) FullScreenON
{
	return NO;
}

- (void) removeLastItemFromUndoQueue
{
	NSLog( @"OSIWindowController removeLastItemFromUndoQueue CALL SUPER ??");
}

- (void) addToUndoQueue:(NSString*) what
{
	NSLog( @"OSIWindowController addToUndoQueue CALL SUPER ??");
}

- (IBAction) redo:(id) sender
{
	NSLog( @"OSIWindowController redo CALL SUPER ??");
}

- (IBAction) undo:(id) sender
{
	NSLog( @"OSIWindowController undo CALL SUPER ??");
}

- (NSMutableArray*) pixList
{
	// let subclasses handle it for now
	return nil;
}

- (int)blendingType{
	return _blendingType;
}

- (void) applyShading:(id) sender
{
	NSLog( @"OSIWindowController applyShading - CALL SUPER ??");
}

- (void) ApplyOpacityString: (NSString*) s
{
    N2LogStackTrace( @"ApplyOpacityString - CALL SUPER ??");
}

#pragma mark-
#pragma mark current Core Data Objects

- (DicomStudy *)currentStudy
{
	return nil;
}
- (DicomSeries *)currentSeries
{
	return nil;
}
- (DicomImage *)currentImage
{
	return nil;
}

-(float)curWW{
	return 0.0;
}

-(float)curWL{
	return 0.0;
}
	

@end

#if defined(__MAC_26_0)
#import <objc/runtime.h>

static const CGFloat kHorosToolbarGlassCornerRadius = 6.0;
static const CGFloat kHorosToolbarGlassPadX = 6.0;
static const CGFloat kHorosToolbarGlassMarginX = 3.0;
static const CGFloat kHorosToolbarGlassPadY = 0.0;

API_AVAILABLE(macos(26.0))
@interface HorosToolbarGlassWrapper : NSGlassEffectContainerView
@property (nonatomic, retain) NSButton *horosIconButton;
@end

@implementation HorosToolbarGlassWrapper
- (void)dealloc
{
    [_horosIconButton release];
    [super dealloc];
}
@end

@implementation NSToolbarItem (HorosLiquidGlassRounding)

+ (void)load
{
    if (@available(macOS 26.0, *))
    {
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            Class cls = [NSToolbarItem class];
            SEL orig[] = {
                @selector(setView:),
                @selector(setMinSize:),
                @selector(setMaxSize:),
                @selector(setImage:),
                @selector(setTarget:),
                @selector(setAction:),
                @selector(setEnabled:),
                @selector(setTag:),
                @selector(validate)
            };
            SEL swiz[] = {
                @selector(horos_setView:),
                @selector(horos_setMinSize:),
                @selector(horos_setMaxSize:),
                @selector(horos_setImage:),
                @selector(horos_setTarget:),
                @selector(horos_setAction:),
                @selector(horos_setEnabled:),
                @selector(horos_setTag:),
                @selector(horos_validate)
            };
            for (int i = 0; i < (int)(sizeof(orig) / sizeof(orig[0])); i++)
            {
                Method m1 = class_getInstanceMethod(cls, orig[i]);
                Method m2 = class_getInstanceMethod(cls, swiz[i]);
                if (m1 && m2)
                    method_exchangeImplementations(m1, m2);
            }
        });
    }
}

- (HorosToolbarGlassWrapper *)horos_wrapInGlassView:(NSView *)view padX:(CGFloat)padX padY:(CGFloat)padY
{
    CGFloat innerW = NSWidth(view.frame);
    CGFloat innerH = NSHeight(view.frame);
    CGFloat glassW = innerW + padX * 2.0;
    CGFloat glassH = innerH + padY * 2.0;
    CGFloat outerW = glassW + kHorosToolbarGlassMarginX * 2.0;

    HorosToolbarGlassWrapper *wrapper = [[[HorosToolbarGlassWrapper alloc] initWithFrame:NSMakeRect(0.0, 0.0, outerW, glassH)] autorelease];
    wrapper.spacing = 0.0;

    NSView *outerContent = [[[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, outerW, glassH)] autorelease];
    outerContent.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    NSGlassEffectView *glass = [[[NSGlassEffectView alloc] initWithFrame:NSMakeRect(kHorosToolbarGlassMarginX, 0.0, glassW, glassH)] autorelease];
    glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    glass.style = NSGlassEffectViewStyleRegular;
    glass.cornerRadius = kHorosToolbarGlassCornerRadius;

    NSView *padContainer = [[[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, glassW, glassH)] autorelease];
    padContainer.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    [view removeFromSuperview];
    [view setFrame:NSMakeRect(padX, padY, innerW, innerH)];
    [padContainer addSubview:view];

    glass.contentView = padContainer;
    [outerContent addSubview:glass];
    wrapper.contentView = outerContent;
    return wrapper;
}

- (void)horos_setImage:(NSImage *)image
{
    [self horos_setImage:image];

    if (@available(macOS 26.0, *))
    {
        if (image == nil)
            return;

        // Only wrap standard image-based NSToolbarItem (not system items or subclasses like NSToolbarItemGroup)
        if (![self isMemberOfClass:[NSToolbarItem class]])
            return;
        if ([self.itemIdentifier hasPrefix:@"NSToolbar"])
            return;

        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton)
            {
                w.horosIconButton.image = image;
            }
            return;
        }

        if (self.view != nil)
            return;

        NSButton *btn = [[[NSButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 32.0, 32.0)] autorelease];
        btn.bordered = NO;
        btn.bezelStyle = NSBezelStyleRegularSquare;
        [btn setButtonType:NSButtonTypeMomentaryChange];
        btn.imagePosition = NSImageOnly;
        btn.imageScaling = NSImageScaleProportionallyDown;
        btn.image = image;
        btn.target = self.target;
        btn.action = self.action;
        btn.tag = self.tag;
        btn.enabled = self.enabled;

        HorosToolbarGlassWrapper *wrapper = [self horos_wrapInGlassView:btn padX:4.0 padY:4.0];
        wrapper.horosIconButton = btn;

        [self horos_setView:wrapper];
        [self horos_setMinSize:wrapper.frame.size];
        [self horos_setMaxSize:wrapper.frame.size];
        self.bordered = NO;
    }
}

- (void)horos_setTarget:(id)target
{
    [self horos_setTarget:target];
    if (@available(macOS 26.0, *))
    {
        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton)
                w.horosIconButton.target = target;
        }
    }
}

- (void)horos_setAction:(SEL)action
{
    [self horos_setAction:action];
    if (@available(macOS 26.0, *))
    {
        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton)
                w.horosIconButton.action = action;
        }
    }
}

- (void)horos_setEnabled:(BOOL)enabled
{
    [self horos_setEnabled:enabled];
    if (@available(macOS 26.0, *))
    {
        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton)
                w.horosIconButton.enabled = enabled;
        }
    }
}

- (void)horos_setTag:(NSInteger)tag
{
    [self horos_setTag:tag];
    if (@available(macOS 26.0, *))
    {
        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton)
                w.horosIconButton.tag = tag;
        }
    }
}

- (void)horos_validate
{
    if (@available(macOS 26.0, *))
    {
        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton)
            {
                id tgt = self.target;
                SEL act = self.action;
                if (tgt == nil && act != NULL)
                    tgt = [NSApp targetForAction:act to:nil from:self];
                if (tgt != nil && [tgt respondsToSelector:@selector(validateToolbarItem:)])
                {
                    BOOL ok = [tgt validateToolbarItem:self];
                    self.enabled = ok;
                    w.horosIconButton.enabled = ok;
                }
                else if (act != NULL)
                {
                    BOOL ok = (tgt != nil && [tgt respondsToSelector:act]);
                    self.enabled = ok;
                    w.horosIconButton.enabled = ok;
                }
                return;
            }
        }
    }
    [self horos_validate];
}

- (void)horos_setView:(NSView *)view
{
    if (@available(macOS 26.0, *))
    {
        if (view != nil &&
            ![view isKindOfClass:[HorosToolbarGlassWrapper class]] &&
            ![view isKindOfClass:[NSGlassEffectView class]])
        {
            NSString *ident = self.itemIdentifier;
            BOOL isExcludedBrowserItem =
                [ident isEqualToString:@"Search"] ||
                [ident isEqualToString:@"TimeInterval"] ||
                [ident isEqualToString:@"ModalityFilter"];

            NSString *clsName = NSStringFromClass([view class]);
            BOOL isSingleNativeControl =
                [view isKindOfClass:[NSButton class]] ||
                [view isKindOfClass:[NSTextField class]];
            BOOL isCustomContainer =
                !isExcludedBrowserItem &&
                !isSingleNativeControl &&
                ![clsName hasPrefix:@"_"] &&
                (([view.subviews count] > 0) ||
                 [view isKindOfClass:[NSMatrix class]] ||
                 [view isKindOfClass:[NSSegmentedControl class]]);

            if (isCustomContainer && NSWidth(view.frame) > 0 && NSHeight(view.frame) > 0)
            {
                HorosToolbarGlassWrapper *wrapper = [self horos_wrapInGlassView:view padX:kHorosToolbarGlassPadX padY:kHorosToolbarGlassPadY];
                [self horos_setView:wrapper];
                self.bordered = NO;
                return;
            }
        }
    }

    [self horos_setView:view];
}

- (void)horos_setMinSize:(NSSize)size
{
    if (@available(macOS 26.0, *))
    {
        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton == nil)
            {
                if (size.width > 0 && size.width < 10000)
                    size.width += (kHorosToolbarGlassPadX + kHorosToolbarGlassMarginX) * 2.0;
                if (size.height > 0 && size.height < 10000)
                    size.height += kHorosToolbarGlassPadY * 2.0;
            }
        }
    }
    [self horos_setMinSize:size];
}

- (void)horos_setMaxSize:(NSSize)size
{
    if (@available(macOS 26.0, *))
    {
        if ([self.view isKindOfClass:[HorosToolbarGlassWrapper class]])
        {
            HorosToolbarGlassWrapper *w = (HorosToolbarGlassWrapper *)self.view;
            if (w.horosIconButton == nil)
            {
                if (size.width > 0 && size.width < 10000)
                    size.width += (kHorosToolbarGlassPadX + kHorosToolbarGlassMarginX) * 2.0;
                if (size.height > 0 && size.height < 10000)
                    size.height += kHorosToolbarGlassPadY * 2.0;
            }
        }
    }
    [self horos_setMaxSize:size];
}

@end
#endif
