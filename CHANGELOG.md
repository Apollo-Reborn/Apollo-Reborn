# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

## [v4.3.1] - 2027-01-01

### Features

- Give each **saved category** a color and a symbol under Settings → Apollo Reborn → Saved Categories, and see them on the saved triangle of posts and comments (#1978, #1982: @DeltAndy123, @icpryde)
  - A saved item's ••• and hold menus have **Categories** to change where it's filed; before, you could only pick one right after saving. In the comments, hold the save button for the same list
  - With All Items showing, the Saved page names each item's category
- Add three **app icons**: Glitch.exe and Blueprint in Helios, and Duo in Concepts (#2000: @IllIIllIllIllII)

### Fixes

- Fix **Pixel Pals** crashing Apollo, or losing the ball, when you fed your pet or started a game while another game was still going (#2001: @icpryde)
- Fix a crash while a **picture** was loading and there wasn't enough memory to draw its blurry preview (#2001: @icpryde)
- Open links written as **app://** on their web page, instead of a tap doing nothing and Open in Safari crashing Apollo (#1981: @EricKirschenmann)
- Go straight to YouTube when it won't play a video in the post, such as an age-restricted one, with **YouTube** set to Play in Post, instead of stopping at an error in the classic player first (#1980: @icpryde)
- Keep a **message thread** open on the same message when you fold, unfold or turn the **iPhone Duo**, along with what you're typing, instead of closing the phone taking you back to Boxes (#2003: @icpryde)
  - On any iPhone with Liquid Glass off, tapping the message box no longer leaves the conversation blank until you scroll
- Stop the picture covering a post's **NSFW** or **Spoiler** tag when its flair is longer than its title, and stop cutting those flairs short (#1986: @icpryde)
- Keep the **search bar** when you come back from a subreddit's search results with Subreddit Headers on and Liquid Glass, instead of it going away while the list was still filtered, and clear the search with one tap of its ⊗ (#1988: @icpryde)
  - On an open **iPhone Duo** in landscape, searching a subreddit no longer leaves a blank gap under the search bar
- Keep the text centered while you type a subreddit's name in the **feed title** on Liquid Glass, instead of it jumping to the right once there's nothing left to suggest (#1987: @icpryde)

## [v4.3.0] - 2026-12-24

### Features

- Put the **Holiday** extras on one page under Settings → Appearance → Theme Manager → **Reborn Themes** → Holiday, with a **Holiday Theme** switch for all of them and a **Snowfall** slider for how much snow falls (#1936: @icpryde)
  - The slider's middle is today's amount and the right end is four times that; dragging it all the way left turns Snowfall off
  - **Subreddit List Icons** replaces the Holiday choice in Feed Shortcuts → Icon Style, and your holiday settings carry over
- Add six more options to the **Holiday** page, all off by default: holiday art on the **Post Action Buttons**, a **Crystal Loader** snowflake for loading spinners, **Candy Cane Threads**, a **Peppermint Jump Button**, **Holly Flairs**, and **Lights & Ornaments** on the Subreddits list (#1941: @IllIIllIllIllII)
- Show **Apollo in your iPhone's language**, or in another one you pick under Settings → Apollo Reborn → **Language**: its own screens, the Apollo Reborn settings, menus, alerts and what VoiceOver reads (#1961: @icpryde)
  - Simplified and Traditional Chinese, Japanese, Korean, German, Spanish, French, Italian, Dutch, Polish, Portuguese (Brazil) and Russian are included, and Google translates 34 more when you pick one
  - Posts, comments and names stay as they are; translating posts is still under Settings → General → Translation
- Play **YouTube** videos right in the post: Settings → General → Open in App → **YouTube** is now a choice of Off, YouTube App, Classic Player or **Play in Post**, and yours stays as it was until you change it (#1965: @icpryde)
  - The video moves to the top of the page when you open the comments, and to the Picture in Picture card when you scroll past it there with In-App PiP on
  - **Open in YouTube**, on the post, the card and in the fullscreen player's menu, carries on from the same second
- Open the **Picture in Picture** card from any feed video with **In-App PiP** on: hold the video and pick Picture in Picture, or tap the PiP button in the fullscreen player, which now also shows with autoplay on and in compact feeds (#1927: @cachrisman, @icpryde)
  - The card keeps playing while you scroll and open other posts, and goes back into its own post when you scroll to it
  - Settings → General → Picture-in-Picture gets **Return Video to Post**, **When Another Video Gets Sound** and **Unmute When Opened**
  - With **Enable PiP When Leaving App** on, **YouTube** videos can play in the system's PiP window too
- Add **Anime Lookup** under Settings → Apollo Reborn → Anime Lookup, off by default: **Look Up Anime** in a post's ••• menu finds the series the post is about, so you can add it to your AniList, MyAnimeList or Kitsu list or open it there (#1939: @icpryde)
  - Links to a series on AniList, MyAnimeList, Kitsu or AniDB open the same sheet, whichever of the trackers your list is on. Looking a series up needs no account
- Keep **subreddits** in **Floating Tabs**: pick Keep in Floating Tab in a feed's ••• menu, for Popular, All, Moderator Posts and multireddits too, and it comes back at the same spot and sort. Up to 8 tabs instead of 5 (#1959: @icpryde)
  - Match threads in football club subreddits show both teams' crests, split on a diagonal in the clubs' colors
  - **Show Outside Apollo**, off by default, lists your tabs in the Dynamic Island and on the Lock Screen while you're in another app (iOS 17 and a build with extensions)
- Press and hold **•••**, **Sort** and the other menu buttons in the navigation bar, or the **feed title**, and slide to an option before letting go, the way iOS menus work, instead of the menu opening only once you lift your finger (#1921: @icpryde)
  - Works on Liquid Glass, with both subreddit switcher styles. With Collapse Navigation Actions on, a tap on ••• still expands the buttons and a hold opens its menu
- Add a **Search Bars** setting under Settings → Apollo Reborn → Interface → Display & Navigation on Liquid Glass: keep the search field under feed titles and Find in Comments in threads (**On**), hide them until you pull down (**Hidden**), or turn them **Off** (#1899: @IllIIllIllIllII, @Dragooon)
  - With Off, ••• → Find in Comments still opens a search bar for that one search, and Settings' own search field hides like Hidden instead
- Add **Customize Editor Toolbar** under Settings → Apollo Reborn → Interface: put the buttons above the keyboard in any order and hide the ones you never use (#1952: @icpryde)
  - With Liquid Glass off, choose which buttons sit in the row and which go in the ••• menu
- Translate your own comment or post title before posting, with a **Translate** button above the keyboard and **Translate To…** in the title's edit menu (iOS 16 and later); turn it off or pick the engine under Settings → General → Translation → Composer (#1949: @icpryde)
- Cap the **iPhone Duo** side rail's Back button and its trophy and ••• pill with **Snow on Tab Bar** too; the caps follow the buttons through presses, menus and folds (#1905: @IllIIllIllIllII)

### Fixes

- Fix a crash when **tapping a comment** to collapse it, which could happen with the same post open twice (#1964: @icpryde)
- Attach photos in the **comment composer** again, instead of "Error Uploading Album … Reddit did not provide upload fields", on API-key and API-Key-Free accounts (#1934: @EricKirschenmann, @icpryde)
- Show the GIF in a **comment** you just posted right away, instead of only its caption until a pull to refresh (#1938: @icpryde)
- Look up **deleted comments** only in the posts you ask for: the setting is now Off or On, and On adds Show Deleted Comments to a post's ••• menu. Always Show is gone, and anyone using it moves to On (#1955: @icpryde)
  - When the archive behind it is down, Apollo says so. With Tap to Show on, one tap opens a hidden comment instead of two, and reopening a post no longer leaves blank rows
- Keep a **spoiler** you've revealed showing in Share as Image, the hold preview and Select Text, instead of it coming back as a SPOILER pill there (#1890: @Thetromboneman1)
- Stop the **feed** freezing for a moment each time more posts load, a freeze that grew the further you scrolled and could make a tap to stop the feed land late (#1926: @icpryde)
- Smooth out jerky **scrolling** with Profile Picture Tab Icon on: the tab's picture was redrawn for every new author that scrolled by (#1957: @icpryde)
- Stop the picture **freezing** for a second or two at the start of a video on very fast connections (#1963: @icpryde)
- Keep a **video** playing after you scrub it when the controls appear mid-slide, instead of it staying paused (#1954: @icpryde)
- Bring back **Download Video…** in the hold menu of feed videos and the video at the top of a post, between Save Video and Share (#1917: @Thetromboneman1)
- Play **streamain** goal clips from r/soccer in the feed again, and add streamff.top (#1968: @icpryde)
- Stop the feed showing through for a moment while a **YouTube** video opens in the classic player, and mark a post read when its X link opens through Nitter or in another app (#1965: @icpryde)
- Unmute the video in **Gallery View**'s viewer and in the **iPhone Duo**'s post column with a **volume button**, as the feed and the fullscreen viewer already do (#1932: @icpryde)
- Leave subreddits on your **Filtered Subreddits** list out of **For You**, as on All Posts and Popular, and move on to the next page when a whole page is filtered (#1924: @icpryde)
- Keep the **subreddits you moderate** when Reddit fails to answer one of the requests for them after a launch or sign-in, instead of the Moderator section, Moderator Posts and mod tools disappearing until a refresh (#1928: @icpryde)
- Show the lock from the first frame when you come back to Apollo the first time after turning on **Lock with Face ID & Passcode**, instead of the feed showing for a moment (#1931: @icpryde)
- Spread **NSFW posts** through r/all with **All+** on, instead of an occasional run of dozens in a row when one post on a page ranked far below the rest (#1933: @icpryde)
- Suggest subreddits in the **Search** tab when a whole word goes in at once, as with a paste or dictation, instead of only the ones Apollo already knew (#1923: @icpryde)
- Animate opening and closing a **multireddit** in the Subreddits list again: the arrow flips and its subreddits slide in and out instead of popping (#1914: @icpryde, @ayelvs)
- Keep the **favorite star** on the right in the Subreddits list when Hide Bars on Scroll hides the bars with Liquid Glass off, instead of one landing on top of a subreddit's name (#1909: @icpryde)
- Dim read post titles in every **Theme Gallery** theme, so you can tell read posts from unread ones; in 65 of the 100 theme modes they looked almost the same (#1900: @icpryde)
- Clear the blue dots on new **app icons** once you've opened their pack, and stop iOS's "You have changed the icon" message after every update on some sideloaded installs (#1948: @icpryde)
- Wrap long limit titles in **Settings** clear of their value on narrow screens or with larger text, and close the keyboard on a tap outside the field (#1940: @icpryde, @AcornElf)
- Forget a post's comment count when you remove it from **Recently Read** or clear the list, instead of the post still showing a "+N" new comments bubble in feeds and "N New" in its thread (#1945: @IllIIllIllIllII)
- Pause **Snowfall** while the photo picker, the Files picker or the share sheet is open, so taps work in them again on a device, such as picking a photo, saving a backup or sending from Messages (#1902, #1915, #1944: @IllIIllIllIllII, @EricKirschenmann)
  - It pauses over Gallery View too, and over a photo opened full screen from the iPhone Duo's Post & Comments
- With **Use GraphQL (Beta)** on, show a subreddit's banner and its sharp icon, draw pictures and videos in post text and comments instead of "[Unknown Image]", and stop a subreddit you left or joined snapping back when you reopen it (#1929, #1937: @DeltAndy123)
  - A "more replies" row that fails to load tries once more instead of staying put until a pull to refresh
- Hide the tab bar on the first scroll down from the top with **Hide Bars on Scroll** set to Left or Right, instead of it staying up after you go Back (#1920: @IllIIllIllIllII)
- Stop comments and post text flashing on the **Mac** when Apollo's window gains or loses focus (#1956: @icpryde)
- Stop blocked analytics from keeping Apollo running after you leave it, and from slowly using more memory while it's open (#1962: @icpryde)
- Keep your place in a thread's comments when you fold or unfold the **iPhone Duo**, instead of the first fold jumping to the top of the thread and later unfolds moving it a few lines (#1925: @icpryde)
- Keep your place in the feed on the folded **iPhone Duo** when you leave Apollo and come back, instead of it landing a few posts higher or lower each time (#1942: @Tokahiro)
- Bring the tab names back when **Icon-Only Tab Bar** is turned off on the **iPhone Duo** after the side rail has shown, even while the bar is minimized (#1919: @IllIIllIllIllII)
- Keep **Back**'s glass bubble in the **iPhone Duo**'s side rail after a menu or a scroll with Collapse Navigation Actions on (#1918: @IllIIllIllIllII)
- Center the **loading spinners** in the list on the folded **iPhone Duo**, Chat's "Opening Messages" included, instead of them sitting too close to the side rail (#1943: @IllIIllIllIllII)
- Show the whole word **Multireddit** under a multireddit's name in the title on the **iPhone Duo**, instead of "Multire…" (#1973: @icpryde)
- Fix **Icon-Only Tab Bar** on the iPad with Liquid Glass off or on iPadOS 18: the icons are whole and evenly spaced, and turning it off brings the tab names back (#1922: @icpryde)

## [v4.2.1] - 2026-12-14

### Features

- Ship **two IPAs**, **Apollo Reborn** and **Apollo Reborn No Extensions**, in place of six: they're the former GLASS builds under new names and install on the same iOS versions as before (#1878: @IllIIllIllIllII)
  - Every source you already use, including Standard, No Extensions and GLASS Icons, now installs the matching build and updates it in place
  - Updating from the Standard build on iOS 26 or 27 turns Liquid Glass on; switch back to the classic look under Settings → Apollo Reborn → Interface → Appearance. Below iOS 26 nothing changes, and the iPhone Duo always uses Liquid Glass
- Add **Holiday extras** under Settings → Apollo Reborn → Interface → Special, all off by default: **Snowfall** across the app, **Snow on Tab Bar**, and **Holiday Tab Icons** (a gift for Posts, a stocking for Inbox, a snowman for the profile, a candy-cane magnifier for Search and a wreath for Settings) (#1896: @IllIIllIllIllII)
  - Feed Shortcuts gets a **Holiday** Icon Style: a gingerbread house for Home, a shooting star for Popular, stacked presents for All and a checked list for Moderator
  - Taps go straight through the snow, and it pauses for fullscreen media, Low Power Mode and Reduce Motion
- Add eight **Christmas app icons**: 8-Bit Noel, Frostbite and Silent Night in Helios, and Fossil Noel, Sleigh Ride, Polar Lights, North Pole and Special Delivery in Apollo Classics, with new covers for both packs (#1893: @IllIIllIllIllII)
  - All eight join the Christmas Daily Spotlight, which now has 15 icons
- Add a **What's New** row to Settings, above Wallpapers, that reopens this version's highlights any time, and a **Release Notes** link on the sheet that shows the version's full changelog (#1875: @IllIIllIllIllII)
- Mark **new settings** with a blue dot, along with every row on the way to them, until you tap the row once (#1888: @IllIIllIllIllII)
  - This release marks What's New, the holiday settings, the eight Christmas icons and the iPhone Duo's Landscape Layout and Link Posts. A new install starts without dots
- Offer to turn on **Polls** the first time you tap an open poll with Polls off, so you vote right in Apollo instead of in the in-app browser, which isn't signed in to Reddit and showed "Page not found" for polls in private subreddits (#1863: @IllIIllIllIllII)
  - **Open in Browser** keeps the old flow and stops asking. You aren't asked if you've already set Polls yourself, when signed out, or on a poll that's ended or that you've voted in
- Bring **Profile Picture Tab Icon** and **Icon-Only Tab Bar** to the iPad on Liquid Glass, with the tabs at the top or the bottom, and hide the top tabs along with the header when **Hide Header on Scroll** is on (#1870: @IllIIllIllIllII)
  - The bottom tabs are now the same bar as on iPhone, so Hide Style (Fade, Down and Minimize on iPad), badges and Swipe Tab Bar to Navigate work as they do there; a Left or Right Hide Style from an iPhone backup becomes Minimize
  - The selected top tab takes your theme's accent instead of system blue
- Add a **Post & Comments** landscape layout for the open **iPhone Duo** under Settings → Apollo Reborn → Features → iPhone Duo → Posts: a post opens full width, and with Split View on, its picture, gallery, video, link page, text or poll shows in a column beside its comments that you can drag to resize (#1877: @IllIIllIllIllII)
  - Feed & Comments stays the default and works as before
  - Link Posts picks Load Automatically or Tap to Load, and Apollo's Always Use Reader Mode opens link pages in Reader there too

### Fixes

- Fix a **crash** when you tap a comment just as the list changes, and one on the next keystroke after picking a u/ or r/ suggestion in the **composer** (#1849: @icpryde)
- Show each subreddit's own posts with **Use GraphQL (Beta)** on, instead of a second subreddit showing the first one's posts under its name, and draw GIFs in comments instead of "[Unknown Image]" (#1842: @icpryde)
  - Pictures in a comment no longer get an extra "Image" link under them
- Show the Reddit sign-in sheet when **Sign In with Reddit** on Setup's Reddit API Key page uses a Web app API key (an http or https redirect URI), instead of nothing happening (#1884: @nickclyde)
- Open the same **hold menu** on a feed video or GIF as inside its post (Copy Link, Save Video or Save GIF, Share), and copy or share the post's v.redd.it link instead of a silent playback file (#1879: @IllIIllIllIllII)
  - A GIF from another site that's been removed is copied, shared and saved from Reddit's own copy
  - In **Gallery View**, holding a picture right after closing its menu opens the menu again, instead of nothing for a second or two
- Play **videos in comments** and in a post's text on their own when inline autoplay is set to Always, instead of them staying paused behind a play button, and give them the post video's hold menu with **Save Video** (#1895: @IllIIllIllIllII)
  - Inline Media Settings' Autoplay Inline GIFs is now **Autoplay GIFs & Videos** and keeps your choice
- Unmute the video playing in the feed or at the top of a post when you press a **volume button**, as the fullscreen viewer does, instead of the press only changing the volume (#1885: @icpryde)
  - The video stays muted while another app is playing audio or the Picture in Picture card is playing with sound
- Leave the posts your **Filters & Blocks** hide out of **Gallery View**, instead of filtered subreddits, keywords and Post Filters coming back in its grid (#1881: @icpryde)
- Zoom **Gallery View** out when your first finger lands near the left edge, instead of the pinch starting a swipe back to the feed (#1852: @IllIIllIllIllII)
- Highlight a held post or comment in the color for Apollo's own light or dark mode with a **custom theme**, instead of the other mode's color when Apollo's mode doesn't match the iPhone's (#1865: @IllIIllIllIllII)
- Check **For You** in Home's classic Sort by… menu while it's your Home feed, instead of Best (#1850: @IllIIllIllIllII)
- Say someone's **Posts** may be hidden by them when their profile shows none, as Comments already does, instead of "No submitted posts", which read like a failed load (#1864: @icpryde)
- Keep a subreddit's header hidden while you type in its **search** with Compact or Immersive headers on Liquid Glass, instead of it coming back whenever a search matches no posts (#1880: @icpryde)
- Keep the optional text on one-photo posts when **Media Upload Host** is **Image Chest**, instead of posting just the photo (#1886: @IllIIllIllIllII)
- Play **GIFs and videos** in posts and the feed again with **iPad Layout** on, instead of a GIF at the top of a post staying on its blurred preview and feed videos never starting (#1848: @icpryde)
- Keep the **system Picture in Picture** window playing when you swipe home from a fullscreen video with Autoplay GIFs/Videos on, instead of it closing a second or two later (#1859: @cachrisman)
- Keep feed **GIFs and videos** loading while one of them is slow or stuck, instead of the others sitting on their still frame behind it, and stop the feed briefly stalling while a video's size loads (#1728: @Thetromboneman1)
- Keep the tabs when you turn on **iPad Layout** with Tab Bar Position set to Bottom: iPad Layout shows them at the top, and Bottom comes back when you turn iPad Layout off (#1868: @IllIIllIllIllII)
- Keep the page title and buttons below the tabs with **iPad Layout** in portrait, instead of behind them (#1867: @IllIIllIllIllII)
- Show a **search button** on the iPad's Search tab when the tabs are at the top, which swaps the tabs for the search field, instead of the field sitting under the tabs or taking a row of its own (#1869: @IllIIllIllIllII)
- Fill the landscape screen with **Gallery View** on the open **iPhone Duo**: the Feed Sidebar slides away while it's open, and Gallery's Back, filter and sort buttons move to the top bar instead of covering the grid (#1851: @IllIIllIllIllII)
- Lay out **Community Highlights** in the Focused feed's column on the unfolded **iPhone Duo**, instead of the carousel spanning the whole width beside narrower posts (#1876: @IllIIllIllIllII)
- Open a **Community Highlights** card's post on top of the subreddit on the open **iPhone Duo** in landscape, so Back returns to the subreddit, instead of the post replacing it (#1855: @IllIIllIllIllII)
- Move a profile's **•••** and Accounts buttons below the status icons on the open **iPhone Duo** in landscape, so a Live Activity no longer covers ••• and stops it working (#1853: @IllIIllIllIllII)
- Shorten a thread's title with "…" when a Live Activity pushes the buttons toward it on the unfolded **iPhone Duo**, instead of the title running under them, and keep the title still while a thread opens on Liquid Glass (#1882: @IllIIllIllIllII)
- Show each section's own note in Interface settings on the **iPhone Duo** after switching tabs or rotating, instead of the Tab Bar note drawn over Menus (#1873: @IllIIllIllIllII)

## [v4.2.0] - 2026-12-04

### Features

- Add Reddit's **For You** feed to Home: pick For You in Home's Sort by… menu to see the posts Reddit picks for you, drawn with Apollo's own post cards (#1641: @jordanearle)
  - It needs a signed-in account: API-Key-Free accounts load it right away, and API-key accounts sign in to reddit.com once, the same sign-in Polls use. It stays on across launches until you pick another sort
- Add **GraphQL (Beta)** for **API-Key-Free** accounts: with **Use GraphQL** on, Apollo loads a subreddit's posts, a post's comments and their "more replies" through Reddit's GraphQL API, the one Reddit's own apps use, which Reddit counts separately from the usual rate limit (#1811, #1818: @DeltAndy123, @icpryde)
  - Off by default under Accounts & API Keys → Routes → GraphQL (Beta). It covers a subreddit's Best, Hot, New and Top, its details, threads and lookups by ID such as your subreddits' icons; Home, r/all, profiles, search and everything you post take the usual route, as does anything it can't answer
  - While the usual route waits out a rate limit, a subreddit's next page and a thread's "more replies" keep loading through GraphQL
- Turn the composer's **formatting bar** into a floating Liquid Glass capsule with every option in one strip you swipe sideways, including Spoiler, Strikethrough, Header, lists, Code, Text Faces and SpongeText that used to sit behind ••• (#1718, #1799: @IllIIllIllIllII, @icpryde)
  - r/ and u/ suggestions and Add Title To Link now show inside the capsule, and the strip scrolls even with Disable Left Swipes and Disable Right Swipes on; the classic look keeps Apollo's bar
- Give the **comment and post composers** a modern look on iOS 26: on Liquid Glass, Distinguish and Sticky become capsules, the "replying to" text sits in a rounded card and Post fills with your accent, and new posts' Media, Link and Text tabs use rounded cards like Poll (#1723: @IllIIllIllIllII)
  - The rounded post tabs show on the classic look on iOS 26 too, and on the closed iPhone Duo the post-type picker no longer runs under the status column
- Play **GIF galleries** in the feed: Reddit galleries with GIFs now use the swipe-through gallery instead of a still three-image collage, and the page you're on plays muted and looping while it's on screen (#1776: @IllIIllIllIllII)
  - It follows Apollo's Autoplay GIFs/Videos setting, and galleries that mix images and GIFs work too
- Open follow-up choices as **submenus** in Liquid Glass menus, such as Top's time ranges under Sort and the Delete confirmation under a post's or comment's •••, instead of closing the menu and opening a new one (#1766: @DeltAndy123)
  - This also covers Add to Multireddit, Default Posts Sort, Default Reddit to Load → Multireddit and moderator menus such as Comment Nuke, the Mod Log filters, Unapprove and Unmute Modmail
- Add **Reddit Tracking** under Privacy so your accounts aren't tied together: Apollo stops sending this phone's ID when it asks Reddit for a signed-out token, keeps Reddit's visitor cookies off requests made as your accounts, and clears Reddit's leftover site data before another web sign-in (#1816: @icpryde)
  - **Send Device ID** and **Keep Reddit Cookies** bring the old behavior back and are off by default; a **User Agent** picker offers Default or this device's Safari, which stays current after iOS updates
- Show a red **suspension banner** when Reddit has suspended your account, with the time left and a tap to read Reddit's notice, instead of comments failing with "Authentication Error" and API-Key-Free accounts hitting the rate limit with no reason given (#1772: @icpryde)
  - It reminds you at most once a day (once a week for a permanent suspension), its ••• has Remind Me in a Week and Don't Remind Me Again, and **Suspension Banner** under Accounts & API Keys turns it off
  - On API-Key-Free accounts, "Reddit Rate Limit Reached" now shows once per limit and once more when you come back after a minute away, instead of every time you open Control Center or the notification shade
- Translate **Inbox** items too: with **Enable Bulk Translation** on, replies, mentions and messages follow your Translation Mode, with the same Translated from … line and tap to see the original as comments (#1713: @icpryde)
  - In Manual (Globe) mode each Inbox item gets its own Translate tap; private message threads and modern Modmail aren't translated yet
- Rework **Filters & Blocks**: each list (Filtered Keywords, Filtered Subreddits, Blocked Users, Subreddit-Specific Filters and Subreddit Name Filters) folds under a heading with its count, its Add row stays in reach while folded, and Tag Filters shows its options only while it's on (#1822: @icpryde, @AcornElf)
  - **Sort Alphabetically**, on by default, lists keywords, filtered subreddits and blocked users A-Z, and filters keep the capitals you type while still matching any case
  - Every add prompt works the same way, and removing a subreddit's filter asks first when it has keywords or flairs
- Add a **Feed Sidebar** beside Posts on the open **iPhone Duo** in landscape, in place of the List button: it lists your feed shortcuts, a Subreddits button for the subreddit list, and your favorites, followed users or multireddits, and switches the feed in place when you tap one (#1765, #1774: @IllIIllIllIllII, @nunoo)
  - Off by default: turn on Feed Sidebar on the new **iPhone Duo** page in Apollo Reborn's settings, where Sidebar Style picks Standard or Liquid Glass and Show in Sidebar picks Favorites, Multireddits or Both
  - The subreddit list's **Panel Style** moved to the same page from Subreddits, keeping your choice
  - Opening a thread beside the feed in Split View swaps the sidebar for the List button until you close it, and a Back swipe from the feed's edge then closes the thread
- Move both columns with your finger when you swipe a thread closed or swipe forward to bring it back on the open **iPhone Duo**, the way the Back button animates them, instead of sliding a picture of the thread over a stretched feed that only resized when you let go (#1725: @IllIIllIllIllII)
  - A thread you swipe back keeps its Find in Comments bar and header video, and a swipe you let go of early leaves the thread as it was
- Add **Mark Stickied Posts Read** so Mark Read on Scroll also marks stickied posts read once you scroll past them, which Apollo never did (#1795: @icpryde)
  - Off by default under Settings → General → Mark Read / Hiding Posts
- Add **Show Hidden Posts** so posts you hid show up again in a subreddit's own feed, while Home, Popular, All and multireddits keep hiding them (#1760: @Tokahiro, @icpryde)
  - Off by default under Settings → General → Mark Read / Hiding Posts → Subreddit Feeds, for signed-in accounts with an API key. It also brings back posts hidden by Hide Read Posts, Auto Hide Read Posts and Reddit's "hide posts I voted on" options
  - A subreddit's ••• menu turns it on or off for that subreddit, and **Remember Per Subreddit** keeps that choice after Apollo quits
- Add a **Monochrome** Icon Style for Feed Shortcuts that shows Tinted's icons in white in Dark Mode and black in Light Mode, under Subreddits → Feed Shortcuts → Icon Style (#1749: @IllIIllIllIllII)
- Add Liquid Glass versions of Qi Sandor's **Ye Snow Guardian** and **Gingerbread George** to the **Classics** app icons, and show them in the Christmas Daily Spotlight in place of the Ultra ones (#1830: @IllIIllIllIllII)
- Show **Friends**, the **flair picker** and a subreddit's **Bans**, **Mutes**, **Approved Submitters** and **Removal Reasons** as rounded inset cards on iOS 26, like Settings and Apollo's other lists (#1819: @IllIIllIllIllII)
  - On Liquid Glass, Bans, Mutes and the Mod Mail inbox give their two top-right buttons room instead of squeezing them into one pill

### Performance

- Load Reddit's **Chat** page the first time you open the Inbox instead of in the background at every launch when **Use Modern Reddit Chat** is on, and check for new chat messages without loading reddit.com in a hidden page (#1812, #1811: @DeltAndy123)

### Fixes

- Play **Reddit videos and GIFs** when Reddit fails to serve them, instead of a GIF label with no sound, a spinner that never ends, a black viewer, or Apollo freezing for several seconds as you open the post (#1726: @icpryde)
- Stop **API-Key-Free** sign-ins being treated as expired after Reddit began refusing Apollo's account check, which could ask you to sign in again on a working account; Apollo also reads your Blur mature (18+) images and media preference again (#1780: @DeltAndy123)
- Load **post flairs** when submitting a post, and **View Moderators**, again on **API-Key-Free** accounts, instead of a flair menu with only Cancel and an empty moderator list; the user flair editor shows each flair's emoji and text limits again (#1734: @DeltAndy123)
- Post from **API-Key-Free** accounts Reddit asks for a captcha, such as new or low-karma ones, instead of "Server Error" on every try, and see "Posted!" for image posts from them instead of an error for a post that went up (#1793: @icpryde)
  - If Reddit still wants a captcha, the composer keeps your draft and says so; the sidebar's widgets, your own flair, modmail and moderator lists also load again on these accounts a day after signing in
- Wait for Reddit's rate limit to reset before loading more of a list on **API-Key-Free** accounts, then load it by itself, instead of showing "Loading next page failed" each time you scroll near the end (#1788: @icpryde)
- Make **Add Friend** and **Remove Friend** stick on **API-Key-Free** accounts, instead of saying "Added friend!" and the friend being gone after you reopen Apollo (#1792: @icpryde)
- Load a subreddit's **flair emojis** on **API-Key-Free** accounts in subreddits that don't let you pick your own flair, such as in your flair on a comment you just posted and on Floating Tabs match-thread crests, without loading the subreddit's page in the background each time (#1806: @DeltAndy123)
- Finish **signing in with an API key** from Issue Signing In and with any Redirect URI, instead of a Safari page saying the address is invalid or an Accept button that does nothing (#1764: @DeltAndy123)
  - Apollo now picks the sign-in sheet for you, so **Universal OAuth Sign-In** is gone: the system sheet, with passkeys and Sign in with Apple, on iOS 16 and later, and the in-app sheet for "Web app" keys and iOS 15
- Fix Apollo **crashing at every launch** on some jailbroken iOS 14 devices since 4.1.0 (#1756: @icpryde)
- Fix a **crash** right after opening an image when Apollo is low on memory, caused by link cards looking for faces to frame their image around (#1748: @icpryde)
- Fix a **crash** on iPad when you tap Share in the **YouTube player**'s long-press menu; the share sheet now opens in the middle of the screen (#1832: @icpryde)
- Fill the screen with tall images and vertical videos in the **fullscreen viewer**, and land the opening zoom where the media ends up, instead of black bands above and below and a jump right after it opens (#1739: @IllIIllIllIllII)
  - Tall media now runs under the Dynamic Island and home indicator, like Photos; Close, the page count and the vote bar stay on top
- Zoom open any page you tap in a **feed gallery**, instead of pages after the third fading to black until the image downloads (#1738: @IllIIllIllIllII)
- Show each post once on **Home** and other feeds when Reddit sends the same post more than once, instead of repeats that vanish and make the list jump when the next page loads (#1747: @icpryde)
- Show Reddit's **content warning** when you open a subreddit Reddit puts one in front of, such as r/Drugs, and accept it with **Continue**, instead of "Couldn't load posts" every time until you accepted it on Reddit's website (#1796: @icpryde)
  - After **Not Now**, the feed says the subreddit has a content warning and **View Warning** opens it again. API-key accounts that haven't signed in to reddit.com, the sign-in Polls use, get **Open Reddit** in place of Continue, and an expired sign-in asks you to sign in again
- Keep **subreddit icons** after relaunching Apollo, instead of Favorites and other subreddits in the subreddit list going back to letter placeholders every other launch (#1803: @DeltAndy123)
- Slide out just the subreddit you **swipe to Unfavorite** in the subreddit list, instead of other favorites vanishing, a gap opening and a row sliding sideways (#1754: @IllIIllIllIllII)
- Keep **Moderator Posts** hidden in the subreddit list after you hide every subreddit you moderate, instead of Edit bringing it back and leaving a gap in your favorites (#1775: @IllIIllIllIllII)
- Go forward with a swipe that starts on the subreddit list's **A-Z index**, instead of the index scrolling the list under your finger or blocking the swipe (#1697: @Thetromboneman1)
- Show the right **separators** in subreddit feeds with **Community Highlights** on when sorted by New, Top, Rising or Controversial, instead of a missing line under the first post and a double-thick one where a pinned post was hidden (#1807: @IllIIllIllIllII)
- Load a different community each time you pull to refresh **Random** or **Random NSFW**, and name a banned or private pick in the title and error instead of the previous community (#1724: @DeltAndy123)
- Write **Apollo AI** summaries in the language you picked, instead of sometimes in the article's own language when it's long and in another script such as Arabic (#1737: @icpryde)
- Show a removed, deleted or hidden post's text in **Hidden & Deleted**, on its card and above its comments, instead of a blank space (a hidden post only got its text the second time you opened it) (#1828: @icpryde)
  - Hidden & Deleted now loads on **API-Key-Free** accounts, as the account you're using, and says when Reddit couldn't be asked instead of "No hidden or deleted posts found"
- Keep the **Find in Comments** bar intact on Liquid Glass when you start a swipe back and let go, and fade its match count away with it when it scrolls off, instead of the bar losing its glass or staying stuck in its searching layout and the count floating over the comments (#1808, #1809: @IllIIllIllIllII)
- Hide the header and tab bar as you scroll **Friends**' Posts and Comments and a subreddit's **Traffic Stats** on Liquid Glass, with the tabs under the header hiding along with it (#1814: @IllIIllIllIllII)
- Make **Apollo Reborn's settings rows** the same height as Apollo's own at every text size on the classic look, instead of shorter rows at larger text sizes and on iPad (#1823: @IllIIllIllIllII)
- Keep the feed scrolling when you swipe back from a post after folding, unfolding or rotating the **iPhone Duo**, instead of the feed freezing with overlapping rows until you switched tabs (#1813: @IllIIllIllIllII)
- Fix a crash while using **Find in Comments** on the unfolded iPhone Duo, such as unfolding the phone in the middle of a search (#1778: @IllIIllIllIllII)
- Show feed posts in full on the **iPhone Duo** after you rotate, fold or unfold, switch between the Focused feed and Original, or return to Apollo, instead of some images staying cut off with no vote row below (#1769: @IllIIllIllIllII)
- Switch to the half-folded layout when you half-fold the open **iPhone Duo** in landscape, and back to the flat one when you open it fully, instead of keeping the flat layout until the next fold and then jumping back and forth (#1732: @IllIIllIllIllII)
  - Search's two columns follow the fold too, and other tabs are already laid out for it when you switch back
- Scroll to the top when you tap the top of the screen on the **iPhone Duo** with **Hide Header on Scroll** on, instead of opening the post under your finger once the header has hidden (#1758: @IllIIllIllIllII)
  - Taps near the middle of the top scroll up even with Pixel Pals on, and in the open iPhone Duo's split view a top tap scrolls only the column you tapped
- Reopen the **subreddit list** on the unfolded iPhone Duo where you left it, instead of jumping back to Home, Popular and All every time, and keep your place across rotating, folding and unfolding (#1753: @IllIIllIllIllII)
- Keep the **Settings** page you opened, and your place on it, when you fold or unfold the **iPhone Duo**, instead of the closed iPhone Duo going back to the Settings list and the page coming back several rows off after unfolding (#1833: @icpryde)
- Keep the feed behind a fullscreen image or video the right way up while you swipe it away on the unfolded **iPhone Duo** in landscape, instead of turned sideways with the tab bar across the top (#1740: @IllIIllIllIllII)
- Keep comments in place on the **iPhone Duo** when you let go of a Back swipe with the header hidden, instead of every comment jumping down as the header comes back (#1727: @IllIIllIllIllII)
- Keep the **Saved!** banners for saved images and posts clear of the side rail on the closed iPhone Duo, instead of running under it (#1762: @IllIIllIllIllII)
- Bring back the **•••** button on the iPhone Duo's side rail as soon as you close **Find in Comments**, instead of it staying gone until you leave the thread (#1805: @IllIIllIllIllII)
- Keep **Friends** and **Traffic Stats** clear of the iPhone Duo's side rail, so Friends' Comments tab on the closed iPhone Duo and Traffic Stats' tabs, charts and tables are no longer cut off under it (#1815: @IllIIllIllIllII)

## [v4.1.0] - 2026-11-14

### Features

- Add a **Subreddit Switcher** choice of **Classic** or **Modern** under Interface → Display & Navigation: Classic brings back Apollo's original Favorites popup for title taps and Posts tab holds, and Modern keeps the search sheet (#1604: @IllIIllIllIllII)
  - Classic is the default on regular iPhones, so updating from 4.0.x brings the popup back; Modern is the default on iPhone Duo
  - Modern now opens with the keyboard up and starts loading your pick right away, and on the iPhone Duo holding the Posts tab opens the switcher from the side rail and when unfolded
- Add **Jump Button Navigation** so the comment jump button can step through comments posted since your last visit instead of top-level threads; press and hold to go back one (#1506: @IllIIllIllIllII)
  - Choose Threads (default) or New Comments under Settings → General below Jump Button Position, or from a post's ••• menu; the button shows a NEW label in that mode
- Add **Tint Tab Bar Icons** to give unselected tab icons a muted shade of your theme's accent, on the classic and Liquid Glass tab bars and the iPhone Duo side rail (#1684: @IllIIllIllIllII, @AcornElf)
  - Add **Accent Navigation Buttons** on Liquid Glass to draw Back, toolbar and menu buttons in your theme's accent; titles stay neutral
  - Both are off by default under Settings → Appearance → Theme Manager → Options
- Add **Unread Badges** under Interface to show the Inbox's unread count as a small dot on the tab bar and on the Inbox's Notifications and Chat tabs, and to color unread badges with your theme's accent instead of red (#1680: @icpryde, @AcornElf)
  - Compact Dot on Tab Bar, Compact Dot in Inbox (shown while modern Chat is on) and Theme Color are each off by default
- Show **Hidden & Deleted** in Apollo's own post and comment lists, so results follow your post size, thumbnails, text size, themes, swipe actions and menus, and open their threads like anywhere else (#1485: @IllIIllIllIllII)
  - Items keep their Hidden, Removed or Deleted label, removed posts keep their saved title and media, and the Posts tab has its own Compact Posts / Large Thumbnails button
- Add a **Spelling** setting under Interface → Display & Navigation: Apollo Reborn's screens now use American spelling to match Apollo, and choosing British changes the whole app's spelling to British (#1648: @IllIIllIllIllII)
  - Posts, comments, usernames and subreddit names keep the spelling they were written with
- Add **All+** to blend NSFW posts back into r/all by Reddit's own hot ranking, the way old Reddit's r/all showed them (#1472: @nnastasi)
  - Off by default: turn on Show NSFW in r/all under Posts & Feeds → All+; it applies to the Hot, Best and Rising sorts, and an optional NSFW boost slider moves them higher
- Make swipes on the open **iPhone Duo** follow your finger: Back within a pane, closing a thread, opening and closing the subreddit list and leaving a profile, with a forward swipe to bring a closed thread or profile back (#1656: @IllIIllIllIllII)
  - With **Disable Left Swipes** on, swipe right anywhere in a pane to go Back, folded or unfolded, while galleries and carousels keep their own swipes (#1476: @nnastasi)
  - Turning Split View on or off no longer squashes post and comment text or makes the title bar jump, and sideways drags no longer open posts or start the text loupe
- Add a **draggable divider** between the feed and thread in the open iPhone Duo's landscape split view: hold the grip and drag to resize, and Apollo remembers your width (#1672: @IllIIllIllIllII)
  - It snaps near ⅓, 40%, 50% and 60%; double-tap the grip to return to 50/50
- Use the **Focused feed** layout in open portrait on the iPhone Duo too, and switch layouts from feeds and threads opened in Inbox, Account and Search (#1682, #1652: @IllIIllIllIllII)
  - Tall images, galleries and videos now fill the Focused column instead of half its width
- Add **tabletop video controls** on the half-folded iPhone Duo: a fullscreen video moves above the fold, with large rewind, play/pause and forward buttons, a timeline, mute, Playback Speed and AirPlay below it (#1591: @nunoo)
  - It turns on by itself when you half-fold with a video open and goes back to the normal viewer when you unfold; on every device, Hold for Video Speed no longer fires when you press a video control

### Fixes

- Load **hot**, **new** and **rising** feeds, **more replies** rows and subreddit icons again on **API-Key-Free** accounts after Reddit started blocking them in early November (#1657, #1666: @DeltAndy123)
  - Installs with Use Route Updates on already picked these up; this version builds them in
- Reload a feed that failed because Reddit's rate limit was reached on **API-Key-Free** accounts once the limit resets, instead of leaving "Couldn't load posts" until you pull to refresh (#1670: @icpryde)
  - The empty list says the posts will load when the limit resets, and the Inbox sends one fewer request at launch
- Keep **API-Key-Free Mode** off after you turn it off, instead of it switching back on at the next launch; the account returns to its API key sign-in, or Apollo asks you to sign in again if that sign-in no longer works (#1627: @icpryde)
- Load **more replies** rows and Inbox replies' parent comments again for **API keys** Reddit started refusing in late October (#1620: @icpryde)
- Keep your **subscribed subreddits** in the subreddit list when Apollo's background refresh fails, often right after returning to the app, instead of showing only Home, Popular and All until you pull to refresh (#1674: @icpryde)
- Fix a crash right after opening Apollo on iOS 27.2 with **Liquid Glass** when you switch away while the navigation buttons are still animating in, and a crash opening Settings → General on some iPhone Duo setups (#1630: @icpryde)
- Fix Apollo **freezing** after closing a comment thread on Liquid Glass, most often in the unfolded iPhone Duo split view (#1515: @nnastasi)
- Show **Reddit API Key Required** when you sign in with an API key before adding one, instead of opening Reddit's login page and failing after you log in; **Add API Key** opens Accounts & API Keys (#1597: @icpryde)
- Post a **GIF from your camera roll** in a comment or reply as the animated GIF instead of a still of its first frame, whichever upload host you use (#1669: @icpryde)
  - Subreddits that allow images but not GIFs in comments still get the still
- Start a **YouTube** video in Apollo's player when iOS refuses to autoplay it, instead of the loading screen spinning forever (#1599: @icpryde)
- Stop showing **"Translated from …"** under short comments, names and stretched words that Google only re-spells when it isn't sure of the language (#1675: @icpryde)
- Open an **Inbox reply** or comment link without the Find in Comments bar flashing over the loading page, the comments jumping after they load, or an imgur image showing a link card first (#1602: @icpryde)
- Reopen **Popular** or **All** at launch with Restore Reading Session on, instead of every tab you open snapping back to Posts for a few seconds and the feed never reopening (#1627: @icpryde)
- Open **Community Highlights** cards again on Apollo 1.14 (iOS 14), along with sidebar and settings links, Search tab results and profile social links that did nothing when tapped since 4.0.0 (#1619: @icpryde)
- Open the right action from a subreddit header's **Sidebar** and **Set User Flair** buttons after reordering or hiding items with **Customize Action Menus** (#1596: @IllIIllIllIllII)
- Swipe up on the **Account Switcher**'s list to expand it to full screen and drag down at the top to shrink it, and reorder accounts without the sheet moving (#1645: @IllIIllIllIllII)
  - On the closed iPhone Duo the "Accounts" title is centered, and the per-account API key editor fits with Back inside the sheet and Clear Custom Key for This Account visible (#1683: @IllIIllIllIllII)
- Keep the **Return Button** after a swipe-back you let go of, instead of it disappearing from a page that stayed open (#1678: @IllIIllIllIllII)
  - On the iPhone Duo it is now round like the buttons beside it and stays after List and Split in open portrait
- Point the **Touch ID** prompt at the side button when reopening Apollo in another orientation with Touch ID & Passcode on, instead of a corner of the screen (#1633: @IllIIllIllIllII)
- Slide **navigation titles** left into free space on Liquid Glass instead of shrinking them to "…", such as beside a Live Activity on the unfolded iPhone Duo (#1632: @IllIIllIllIllII)
- Open the **Delete Multireddit** and **Unsubscribe** confirmations beside the subreddit list's Delete button on Liquid Glass, without a dark circle over the list (#1677: @IllIIllIllIllII)
- Polish the **classic (non-Liquid Glass) look** (#1601, #1603, #1605, #1606, #1616, #1617, #1618: @IllIIllIllIllII)
  - Keep the feed search bar readable and in place: tapping it no longer slides the nav bar away, Cancel puts it back, and the subreddit banner stays visible; with Hide Bars on Scroll, scrolling back up and going back bring the header and nav bar back where they belong
  - Match the rows Apollo Reborn adds to Settings to the height of Apollo's own rows, and let you reorder Settings Shortcuts by dragging
  - Open the account switcher as the usual bottom sheet inside posts, with its buttons in your theme color instead of blue
  - Open the ••• on your own profile as Apollo's action sheet, and show the Return Button as a normal navigation-bar button in your theme color
- Make **Swipe Tab Bar to Navigate** work on the iPhone Duo: swipe down the side rail to go Back and up to go Forward, or along the bottom bar in open portrait, with the page following your finger (#1702: @IllIIllIllIllII)
  - On every iPhone, letting go of a Forward swipe early no longer clears your forward history
- Keep the closed **iPhone Duo**'s side rail working when a Live Activity, Moderator or Translate leaves it short of room: More (•••) opens in one tap with Sort, its time ranges and Moderator tools inside, and the subreddit list keeps Edit and Add in the rail (#1473, #1688: @IllIIllIllIllII)
- Center **subreddit headers** beside the side rail on the closed iPhone Duo, so the banner, icon and name aren't cut off by the Back button (#1655: @IllIIllIllIllII)
- Fit the **update prompt** and **What's New** on the closed iPhone Duo, so the version line, Release Notes link and Download IPA aren't cut off and Continue is centered (#1598, #1600: @IllIIllIllIllII)
- Open the unfolded **iPhone Duo** to the subreddit list when **Default Reddit to Load** is set to Lists, and keep the list open when unfolding from it, instead of loading Home (#1676: @IllIIllIllIllII)
- Keep the **comment jump button** in place while swiping back from a thread on the iPhone Duo, instead of it jumping to the left edge as the swipe starts (#1699: @IllIIllIllIllII)
- Show the color and icon behind a **swiped comment** in the unfolded iPhone Duo split, instead of an invisible swipe (#1634: @IllIIllIllIllII)
- Keep scrolling responsive right after you fold or unfold the **iPhone Duo**, instead of the first scroll being ignored or put back (#1497: @nnastasi)
- Keep the keyboard up when you tap a search field on the open **iPhone Duo** with another app's video pinned to the top of the screen, instead of it closing right away (#1705: @IllIIllIllIllII)
- Keep the iPhone Duo feed layout when **Picture in Picture** or another app sits on top of the open Duo: the Feed Layout button shows, media fits the shorter pane, posts are no longer cut off on the right, and Hide Tab Bar on Scroll works (#1693: @nunoo)
- Stop a **forward swipe** on the open iPhone Duo reopening a page you had already left after picking a subreddit or opening a thread (#1489: @nnastasi)

## [v4.0.1] - 2026-10-30

### Performance

- Send fewer Reddit requests on **API-Key-Free** accounts by not repeating link preview lookups for sites that block previews and by briefly reusing the Inbox's reply lookups, so ordinary reading reaches Reddit's rate limit later (#1579: @icpryde)
  - New replies, and anything you post or edit, still refresh right away

### Fixes

- Fix **multi-photo posts** showing a reddit.com link and 0 photos since Reddit began marking their photos as failed, so the gallery, feed carousel, media viewer, Save All and Gallery View show them again (#1589: @icpryde)
  - Covers galleries posted from Apollo with Reddit as the Media Upload Host and from other apps; they show as square cards in the feed
- Fix **API-Key-Free search** showing "Error searching" or "Error loading subreddits" for post search, searching within a subreddit or multireddit, and subreddit search (#1557: @DeltAndy123)
- Fix **All Posts (r/all)** showing "Couldn't load posts" on **API-Key-Free** accounts, for every sort and with Exclude Subscriptions (#1570: @icpryde)
  - All Posts has another way in before Old Reddit, and if Reddit blocks another **API-Key-Free** read, a route update can work around it without an app update (#1594: @DeltAndy123)
- Open the feed you chose to start on again at launch by turning **Restore Reading Session** off by default; it moves to Posts & Feeds → Feed (#1511: @IllIIllIllIllII)
  - A choice you changed yourself in 4.0.0 is kept, so turn it back on there if you relied on the 4.0.0 default
- Fix a crash when opening a **post or comment link** while Reddit is rate-limiting requests, most often right after returning to Apollo; the usual "Error loading comments" banner shows instead (#1572: @icpryde)
- Fix the **home screen icon** turning into iOS's generic grid after installing or updating Apollo with an alternate icon selected (#1554: @icpryde)
  - Apollo re-applies your icon once on the first launch after the update, so iOS shows its "You have changed the icon" alert; tapping the selected icon again under App Icon also redraws it
- Open a tapped **Inbox reply** or comment link directly on that comment, without the post flashing, gliding and snapping into place, and keep your place when returning from a pushed page (#1584: @icpryde)
- Show the **Unrecoverable** label on deleted comments the archive can't restore, instead of a thin, cut-off red strip with only the age showing (#1578: @icpryde)
- Load **Live Interactive Posts** for accounts set to old Reddit, instead of spinning on "Loading interactive post…", and make the ✕ and ••• buttons work in an interactive post's expanded view (#1553: @icpryde)
  - Report from the ••• menu opens and closes properly, and feed cards return to their compact size after closing
- Keep **sign-in**, **Badge Book** trophies and **API-Key-Free** backup reads working for accounts Old Reddit turns away (#1553: @icpryde)
  - The API-Key-Free sign-in sheet no longer offers Switch to Old Reddit
- Open a just-posted **video post** with its video playing from the "Posted! Tap to view." banner, instead of a still image (#1413: @icpryde)
  - The banner now waits until Reddit finishes processing the video, so it can appear a few seconds later; applies to videos uploaded with **Media Upload Host** set to Reddit
- Stop the **media post composer** jumping when you pick a flair or photo with a title that wraps onto two or more lines (#1571: @icpryde)
- Open the **subreddit switcher** with the keyboard down, so your favorites stay visible until you tap the search field (#1564: @IllIIllIllIllII)
- Stop the rows Apollo Reborn adds to the classic (non-Liquid Glass) post **••• menu** turning green on subreddits you moderate; they follow your theme again, and **Remove from Recently Read** is red (#1566: @IllIIllIllIllII)
- Bring back the **Search tab**'s search bar and tab bar on a downward flick after **Hide Bars on Scroll** hid them on the classic (non-Liquid Glass) look, instead of leaving them hidden until Apollo restarts (#1575: @icpryde)
- Stop quick **Posts tab** taps on Liquid Glass opening a post or username behind the tab bar while going back a page; repeated taps keep stepping back right away (#1512: @IllIIllIllIllII)
- Let a swipe over **Community Highlights** go Back once the carousel is at its first highlight, and Forward at its last when there is a page to go forward to, instead of only bouncing (#1577: @icpryde, @nnastasi)
- Make **Open in Apollo (Manual Fallback)** open Apollo directly when Link Companion isn't installed, instead of reloading the page and hiding its button (#1574: @icpryde)
  - iOS asks before switching to Apollo; the fix comes with the IPAs that include the Safari extensions
- Polish the unfolded **iPhone Duo** split view: Gallery View uses the whole screen instead of sitting partly behind the feed column or sidebar, and the YouTube loading screen covers the whole split instead of one column (#1496, #1516: @nnastasi)
  - The comment jump button stays inside the comments pane for every Jump Button Position, and off the fold when partially folded (#1490: @nnastasi)
- Fix **iPad Layout (Beta)** crashing Apollo Reborn settings when Liquid Glass is off, and fix the Subreddits list, feed rows, pane titles, selection outlines and sign-in notice being squeezed, clipped or hidden under the sidebar (#1504: @DeltAndy123)
  - iPad Layout now needs iPadOS 26 or later with Liquid Glass on; message threads always show their reply bar, and the Account tab's Saved, Hidden & Deleted, Recently Read and Friends rows highlight and take keyboard focus one at a time

## [v4.0.0] - 2026-10-25

### Features

- Add **iPhone Duo** support with layouts that adapt to the closed display, open portrait, open landscape and partially folded positions, using the existing Apollo Reborn builds (#1245: @IllIIllIllIllII)
  - Browse a feed beside its comments, choose Original or Focused content widths, and open the subreddit list in a Standard or Liquid Glass panel
  - Inbox, Account and Settings gain sidebar/detail layouts in open landscape, while Search can keep results beside the page you open
  - Pixel Pals is unavailable on Duo; regular iPhones keep it
- Add an optional **iPad Layout (Beta)** on iPadOS 18 and later, with a native sidebar, adjustable feed and reader columns, and full-width Gallery View (#1385: @jordanearle)
  - Try it from the one-time invitation or turn on iPad Layout under Interface; quit and reopen Apollo to apply it, or turn it off to return to the classic layout
- Add **Restore Reading Session** to reopen your last feed, post and nearby reading position after iOS closes Apollo, including feed and comment sorting (#1441: @Thetromboneman1)
  - On by default under Media → Browsing; explicit links and notifications take priority, and turning it off deletes the saved session
- Add a **Setup Assistant** for new installations to connect or restore, choose Classic, Balanced or Full Featured preferences, select appearance, and review before applying (#1401: @jordanearle)
  - Existing users can open it from Apollo Reborn settings with Keep My Settings selected; updating does not automatically apply a preset
- Rework **Gallery View** with faster opening, pinch-to-resize tiles including a denser four-column layout, and native press-and-hold menus in the grid and fullscreen viewer (#1389, #1434: @icpryde, @IllIIllIllIllII)
  - Sports clips can play silently in the grid, newly visible tiles start reliably, and returning from a fullscreen image no longer leaves a black screen
- Open **Gallery View** for All Saved or a selected **Saved category**, with empty categories shown without an endless spinner (#1440: @IllIIllIllIllII)
- Rebuild **Recently Read** as a native Apollo feed that follows your post layout, thumbnails, text size, themes, swipe actions and menus (#1442: @IllIIllIllIllII)
  - Open it from its own row on your profile, switch its layout without changing other feeds, clear the history, or remove individual posts
- Add **Recently Visited** subreddits to Search, with configurable section order and limits under Subreddits settings (#1404: @IllIIllIllIllII)
  - History clears on restart or account change and is not saved to backups
- Add **Add Downvote Tap** under Posts & Feeds → Info Row so tapping a score can cycle through upvote, downvote and no vote; off by default (#1403: @AcornElf)
- Add a **Subreddit Icon** switch to Compact and Immersive subreddit header layouts, updating the preview and live header together (#1426: @IllIIllIllIllII)
- Feature seasonal icons in **Daily Spotlight** around holidays, including Apollo's original holiday icons; the spotlight now shows six picks (#1390, #1245: @icpryde, @IllIIllIllIllII)
- Tint **Apollo Reborn maintainer usernames** purple in posts, comments and the Inbox, while retaining their real profiles and normal moderator indicators (#1411: @IllIIllIllIllII)
- Make **Bug Reports** attach a removable debug log automatically, and mask usernames, account details, links and sensitive values before logs are exported or shared (#1422, #1423: @icpryde)
  - Export Debug Logs now shares a file that can be attached on GitHub; subreddit names, post/comment IDs and diagnostic details remain readable

### Performance

- Reduce unnecessary **API-Key-Free** requests by fetching subscriptions in larger pages and, with Reduce Rate Limiting on, batching feed avatars by page; interrupted subscription refreshes keep the existing list (#1416: @icpryde)
  - Deleted or unavailable Bluesky previews stop repeatedly fetching themselves and using Reddit requests as a fallback

### Fixes

- Refine **Duo navigation** with steadier feed positions and search bars when columns change, a smoother subreddit drawer, correct Home/Popular/All restoration, and Reddit links opened from Settings routed to Posts (#1470: @nnastasi)
  - Resume videos that were playing before folding or unfolding, covering both shared Reddit videos and direct-player media
- Center **folded Duo title pills** in the usable header and keep composer text clear of the right-hand system strip, with correct wrapping and height through folding and unfolding (#1480: @jordanearle)
- Keep the same **Duo comments thread** when returning from a linked subreddit after rotation or folding, and let the drawer return to an older retained feed correctly (#1464: @jordanearle)
- Correct **Duo video autoplay** around the side rail and both columns' navigation bars (#1466: @kiliantyler)
- Keep **View All Comments** visible inside its Duo comments pane when opening a specific comment (#1468: @d0lb33)
- Stop the hidden **subreddit index** swallowing favorite taps and scrolling near the stars on Duo (#1469: @kiliantyler)
- Open **native action menus** from controls moved into UIKit's overflow menu instead of silently dismissing without showing the actions (#1474: @kiliantyler)
- Keep loading **API-Key-Free Inbox** rows when looking up a reply's quoted parent fails, showing the messages without that quote (#1455: @icpryde, @DeltAndy123)
- Keep **API-Key-Free infinite scrolling** retryable after Reddit returns a rate limit or block page, rather than treating the refusal as the end of the feed (#1424: @icpryde)
- Load the next feed page when **Hide Read** hides every loaded post, including with Infinite Scrolling off (#1412: @icpryde)
- Fix **Reddit image uploads** becoming broken links when Imgur is selected, single-photo comment uploads failing, and synthetic album links in comments (#1402, #1406: @jordanearle, @IllIIllIllIllII)
  - Previously broken uploads still need to be uploaded again
- Give **inline comment images and GIFs** Copy Image, Save Image and Share actions, and open loaded images fullscreen without a second loading fade (#1400: @IllIIllIllIllII)
- Show the correct **image, GIF, video and album menus** when pressing and holding media inside a post, including Save All Media for albums (#1435: @IllIIllIllIllII)
- Fix a crash when opening a **compact album** from its long-press preview (#1398: @IllIIllIllIllII)
- Fix crashes while **feed videos** wait to play and while **deleted comments** are being prepared (#1428, #1450: @Thetromboneman1)
- Keep a playing **feed video's sound and mute icon** in step when opening its post, including with the phone's silent switch on (#1425: @icpryde)
- Stop **rich link cards** shifting the feed or changing their image crop after voting (#1457: @icpryde)
- Open **Find in Comments** from the Liquid Glass post menu with its search field, keyboard and result navigation working correctly (#1446: @icpryde)
- Keep a collapsed **feed search bar** hidden when returning from the fullscreen image viewer (#1447: @Thetromboneman1)
- Bring back the complete **Liquid Glass tab bar** after swiping back from Edit Profile, including its glass background (#1431: @icpryde)
- Refresh **subreddit icons and banners** from current Reddit artwork instead of retaining older images (#1396: @IllIIllIllIllII)
- Preserve **usernames in comment and post headers** by shortening flair first, while keeping timestamps and other trailing details visible (#1366: @AcornElf)
- Open **Reddit social links** on profiles directly in Apollo instead of the browser (#1407: @IllIIllIllIllII)
- Explain why **Notifications settings** are unavailable when no notification backend is configured, instead of spinning forever (#1399: @IllIIllIllIllII)
- Open **Poll, Media, Link and Text** post shortcuts in the correct editor even when the composer finishes preparing after its sheet appears (#1414: @IllIIllIllIllII)
- Keep the separator below **Home's first post** visible after switching tabs and refreshing (#1405: @IllIIllIllIllII)
- Stop the **Boxes title** truncating after returning from an inbox on Liquid Glass (#1395: @IllIIllIllIllII)
- Apply a **custom theme's bar color** behind classic feed and comment search bars with Pure Black Dark Mode off (#1459: @icpryde)
- Match the **Portrait Lock settings** page to the inset, rounded style of other settings screens (#1410: @IllIIllIllIllII)
- Check for **updates** every 15 minutes while Apollo is active, and remember Later for the same version for 24 hours across restarts (#1436: @IllIIllIllIllII)

### Known issues

- Reddit currently blocks the **API-Key-Free** route used for Load More Comments and some post/subreddit lookups; the Inbox failure fallback above does not repair that route.

## [v3.9.0] - 2026-10-09

### Features

- Add an **in-app update prompt**: from the next release on, Apollo Reborn checks for updates once a day and, when one is out, lets you send it to AltStore, SideStore, Feather, or FlareStore or download the IPA, with the release notes a tap away (#1343: @IllIIllIllIllII)
  - Tap **Later** or **Skip this version** to put it off, check any time with **Check for Updates** (About), or turn off **Automatic Update Checks** (Privacy, on by default); jailbreak installs don't check
  - What's New now shows the app icon you picked instead of the default one
- Open the **subreddit switcher** as a native sheet when you tap a feed's title, with search, your favorites, and live results, instead of the small floating dropdown; typing a multireddit like apple+iphone still works (#1313, #1387: @IllIIllIllIllII)
  - Press and hold the **Posts** tab to open it while a feed is open, now on Liquid Glass too, and the search field stays in place as you scroll the sheet
- Add a **Liquid Glass** switch (Interface → Appearance, on by default) so Liquid Glass builds can use Apollo's classic look without installing a different IPA; quit and reopen Apollo for the change to apply (#1384: @IllIIllIllIllII)
  - Shown on Liquid Glass builds on iOS 26 and later, except inside LiveContainer; while it's off, Liquid Glass-only options are hidden
- Add a **Minimize** Hide Style for **Hide Bars on Scroll** (Interface → Tab Bar, Liquid Glass) that shrinks the tab bar into a small glass pill showing the current tab as you scroll, like Safari; tap the pill or scroll back up to bring the full bar back (#1349, #1384: @IllIIllIllIllII)
  - With any Hide Style on Liquid Glass, a tab bar or header hidden by scrolling now slides back in when you open a page or go back or forward, and the tab bar no longer comes back on its own after 30 seconds
- Add **Reduce Rate Limiting** (Accounts & API Keys → Experimental, off by default) so **API-Key-Free** accounts hit Reddit's request limit less often: profile pictures load in batches without their collectible frames, Community Highlights refresh every 30 minutes instead of every 2, and your sign-in is checked less often (#1369: @icpryde)
  - Apollo offers it once: when you sign in without an API key, or, if you're already signed in, the first time you hit the limit
  - Even with it off, API-Key-Free accounts skip repeated account requests at launch and when you come back to the app, Community Highlights wait out a rate limit, and your own profile no longer shows "has been banned" during one
- Add **Kagi** to the Search tab's **Search With** menu for Kagi subscribers: paste your Kagi Session Link once, then search Reddit through Kagi with the same result cards, Read More, and filters as Google, plus each post's score, comments, and age right away (#1305: @nickclyde)
  - Each page of results counts as one search on your Kagi plan; change or remove the link under Accounts & API Keys → Kagi Search
- Add **Open via Nitter** (Open in App → X / Twitter, off by default) to open X and Twitter links on a Nitter instance you pick from a live list or enter yourself, so you can read posts and profiles without an X account (#1334: @nickclyde)
  - Shared and copied links stay on x.com
- Open **Edit Profile** (your profile's ••• menu) inside Apollo on iOS 16 and later, signed in as the current account and styled with your theme, instead of in Safari, which often wasn't signed in (#1367: @icpryde)
  - API-key accounts without a **Reddit Web Sign-In** are asked to sign in once first
- Add **True Black Keyboard** (Interface → Display & Navigation, off by default) to make the keyboard's background pure black for OLED screens, in dark mode, light mode, or always (#1316: @IllIIllIllIllII)
- Add **Settings Icon Theme** (Settings → Appearance → Other, Light by default) to show settings icons as colored symbols on dark tiles, like iOS Settings in dark mode, either always (Dark) or only in dark mode (System) (#1377: @IllIIllIllIllII)
  - Pixel Pals now gets a rounded-square icon with your current pet, and the main Settings list drops its duplicate Apollo Ultra row (it's still under About)
- Add a **User Profiles** settings page that brings Profile Layout, **Show User Profile Pictures**, and **Profile Picture Shape** together, with a live sample comment showing how profile pictures look (#1352: @IllIIllIllIllII)
  - Show User Profile Pictures and Profile Picture Shape move here from Interface → Display & Navigation
- Reorganize **Subreddits** settings into Subreddit List, Subreddit Appearance, and Search Tab Sources, and redesign **Subreddit List Sections** (formerly Subreddit Sections) with a preview that looks like your real subreddit list (#1350, #1351: @IllIIllIllIllII)
  - **Show Subreddit Icons** moves here from Apollo's Appearance settings, and Section Order rows now drag by their handle
  - Also fixes subreddit list rows keeping the previous light or dark mode's colors with **Subreddit List Enhancements** off
- Rework **Customize Action Menus** (Interface → Menus, formerly Action Menus) with clearer descriptions, a summary only on menus you've changed, **All Menus** showing where each action is hidden, and a **Reset Menu…** that can reset just the order (#1282, #1323, #1368: @AcornElf, @icpryde)
  - Touch-and-hold menus on posts and comments now follow your layout too, so hidden actions stay hidden and the order matches the ••• menu
  - Brings back **Remind Me In…** in the ••• menus on posts and comments on Liquid Glass, and lets you hide or move it
- Add a **Comment Link** option to **Share as Image**: Include Link becomes a **Link** menu with No Link, Post Link, or Comment Link when you share a comment, and comment GIFs shared as video carry the chosen link too (#1278: @Thetromboneman1)
  - If Include Link was on, it carries over as Post Link
- Add tile size buttons to **Gallery View** (the − and + magnifying glasses at the top) to switch between four tile sizes, from a denser grid to a single column; your choice is remembered (#1357: @jordanearle)
- Write **Apollo AI** summaries in your language even when the post, article, or comments are in another one, with a new **Language** setting (Apollo AI → Summaries, Device Default by default) (#1362: @icpryde)
  - Summaries saved before this update are written again the next time you open their thread
- Add **Custom Headers** to Apollo AI's Custom provider, for services that need extra request headers, such as the `x-opencode-session` header OpenCode Go now asks for (#1286: @icpryde)
- Start a **crosspost**'s title as the original post's title, like reddit.com does, with an (x) to clear it; long titles now wrap onto up to five lines instead of being cut off (#1290: @icpryde)
- Show the newest commenter's **profile picture** next to their name in the follow-thread **Live Activity** when **Show User Profile Pictures** is on (#1296: @icpryde)
  - Needs a self-hosted Notification Backend with avatar support
- Add **Witching Hour** and **Count Helios**, two Halloween icons, to the Helios icon pack (#1378: @IllIIllIllIllII)

### Performance

- Use less memory for very large images in **Gallery View**, Image Chest albums, and Chat, which now load at the size they're shown instead of at full resolution (#1320: @ryannair05)

### Fixes

- Fix crashes when adding or removing a **favorite** on the Subreddits list, while writing a **Media** post (for example after changing its flair), and when swiping between pages of the fullscreen **media viewer** (#1336: @icpryde)
- Fix Apollo crashing when you switch accounts with the **Inbox** open, and a rare crash when the Inbox is closed right after it opens (#1284, #1379: @icpryde)
- Fix very long **text posts** showing a blank body at the largest text sizes, or after Apollo had been open a while (#1381: @icpryde)
- Fix **Continue with Google** doing nothing and **Continue with Apple** showing an error on Reddit's sign-in page; both now open Google's or Apple's sign-in in a sheet, with or without an API key (#1372: @icpryde)
- Fix moderator tools for **API-Key-Free** moderators that came up empty, kept spinning, or silently failed (#1298, #1304, #1311: @icpryde)
  - **Removal Reasons**, **Ban Users**, **Mute Users**, **Approved Submitters**, and Apollo's own **Moderator Mail** (with Use Modern Moderator Mail off) now load, and removing a post offers **Add Removal Reason**
  - Bans, moderator invites, and accepting or declining an invite now reach Reddit
- Fix **Set Post Flair** on **API-Key-Free** accounts saying "Flair set!" while the post kept its old flair, and **AutoModerator** saves never reaching Reddit (#1309: @icpryde)
- Fix the subreddit **Sidebar** staying mostly empty and **Set User Flair** showing a blank or outdated current flair on **API-Key-Free** accounts (#1312, #1327: @IllIIllIllIllII, @nickclyde)
  - Image posts in feeds and your current flair no longer rely on Old Reddit, which Reddit is starting to restrict
- Stop the pause of a second or more between **Liquid Glass menus** when reporting a post or comment, setting post flair, or removing a post as a moderator; the next menu now opens right away (#1382: @icpryde)
  - Moderator actions such as Remove, Approve, and Spam also go through right away, and Ban User opens without the wait
- Fix swiping from the left edge still going back with **Disable Navigation Gestures** on (Settings → Gestures), and on Liquid Glass stop a right swipe over a comment leaving the thread instead of running the comment's swipe action (#1370: @icpryde)
- Stop **YouTube** videos on iOS 27 playing with captions you can't turn off; captions now show only when Closed Captions + SDH is on in iOS Settings or you turn on Subtitles in the player (#1371: @icpryde)
- Stop the search bar under the header flashing as a feed or post opens with **Header Style** set to Hard, the iOS 27 default on Liquid Glass (#1373: @icpryde)
- Show a message instead of an endless spinner when a profile's **Comments** or **Posts** come back empty, as they do when someone hides their history, or when a feed or list fails to load (#1341: @icpryde)
- Hide profile stats entirely when **Stat Cards** is off (User Profiles → Profile Layout) instead of falling back to Apollo's karma and account-age row (#1348: @IllIIllIllIllII)
- Fix posts after the first from each subreddit showing an empty circle instead of their **subreddit icon** in Home, Popular, All, and multireddits (#1363: @icpryde)
- Fix tapping the **Posts** tab sometimes stopping short of the top of a long feed; it now goes all the way up like a status-bar tap, and the **Return Button** can take you back (#1360: @IllIIllIllIllII)
- Make the **subreddit header** and **Community Highlights** follow when you switch subreddits from the feed's title, instead of keeping the previous subreddit's (#1287: @icpryde)
- Load **more replies** smoothly: the spinner stays until the replies fade in, and in a translated thread they arrive already translated instead of switching language and shifting the comments below (#1358: @icpryde)
- Fix **Bulk Translation** skipping comments that start with a quote, a list, or a link, and show translated quotes, lists, bold, and italics the way Apollo shows the original (#1294: @icpryde)
- Fix **translation** labels naming the wrong language or showing on text that wasn't translated: "Translated from…", the feed's 🌐 badge and the Translate button now name the language the translation service actually translated from, and skip comments and posts it returned unchanged (#1380: @icpryde)
  - Short comments that were translated without a label before now show one
- Stop a comment's **rich link card** image flashing each time you vote (#1356: @icpryde)
- Say why a **RedGIFs** post couldn't load instead of "RedGIFs error :(", such as removed, not found, not available in your region, or RedGIFs can't be reached (#1359: @icpryde)
- Keep a fullscreen **GIF or video** playing behind the comments sheet you open with **Swipe Up for Comments**, instead of it stopping or the screen going black (#1277: @Thetromboneman1)
- Fade the background when you drag a fullscreen image or video away sideways or at an angle, not only straight up or down (#1320: @ryannair05)
- Fix touching and holding a **modmail** or private message doing nothing on Liquid Glass, and long messages ending in a band of empty space (#1307, #1308: @icpryde)
- Keep **Google** search's cookies across launches on iOS 16 and earlier, so Google stops asking you to sign in or pass its check every time (#1315: @icpryde)
- Fix the **GIF picker**'s search bar looking double-layered on Liquid Glass (#1283: @icpryde)
- Color the navigation and tab bars with your **custom theme**'s Bars & Chrome color on non-Liquid-Glass builds, so the swipe-down search bar in subreddits and posts sits inside the top bar instead of looking like a separate strip (#1280: @Thetromboneman1)
- Fix **Apollo Reborn settings** footers and subtitles growing to body size under Rounded, Serif, and Monospaced theme fonts, and headers and footers keeping the old theme after you change it in **Theme Manager** (#1293, #1297, #1322: @icpryde)
- Stop the **Apollo AI** settings list jumping while you scroll it, after a cancelled swipe-back, and when you come back to it (#1288, #1291: @icpryde)
- Keep the section titles in **Settings Shortcuts** still when you add or remove a shortcut, and on non-Liquid-Glass builds open its menu over the screen you're on when you hold the Settings tab, instead of switching to Settings first (#1355, #1384: @icpryde, @IllIIllIllIllII)
- Stop the **iPad** tab bar covering page titles and the Search tab's search field on Liquid Glass; titles and search fields now get their own row below the tabs (#1314: @IllIIllIllIllII)
  - **Move Tab Bar to Bottom** is now **Tab Bar Position** (Interface → Tab Bar, Top by default), and the tabs keep their text labels in either position
- Reduce post and comment text and icons blanking out on **Mac** when you switch to or away from Apollo (#1301: @Thetromboneman1)

## [v3.8.5] - 2026-09-29

### Features

- Add **Google Search** to the Search tab: tap the magnifier and pick Google to find Reddit threads through Google, with its snippets, Any Time and Exact Words filters, and results that open natively in Apollo (#1260: @icpryde)
- Open the fullscreen image viewer's **Copy / Save / Share** menu where you press and hold, instead of the middle of the screen (#1254: @IllIIllIllIllII)
- Add **Toon Bot** and **Happy Toon Bot** to the Concepts icon pack (#1253: @IllIIllIllIllII)

### Performance

- Make Apollo lighter on memory and quicker to launch: image caches now have size limits and are freed when iOS runs low on memory, the Deleted Comments and sidebar text hooks stay idle when they aren't needed, editing a comment no longer holds up other loads for up to 20 seconds, and launch does less work (#1169: @paradoxally, @icpryde)
  - Also stops the comments title flashing on non-Liquid-Glass builds, and makes **Remember Post Sort** open posts from links, the inbox, or Floating Post Tabs in your saved sort straight away instead of reloading them
- Stop the **AI comment summary** from re-running over and over while you scroll a thread (#1270: @Thetromboneman1)
- Stop filtered posts leaving stacks of gray gaps in feeds, correcting just the affected rows instead of redrawing the whole feed (#1274: @Thetromboneman1)

### Fixes

- Fix a feed **crash** when several RedGIFs posts load at once, most often right after launching or switching accounts (#1251: @icpryde)
- Fix a crash tapping "Translated from…" on a recovered **deleted comment** (#1222: @icpryde)
- Fix **RedGIFs** posts showing "RedGIFs error" on every post after switching Wi-Fi, cellular, or VPN, and on older RedGIFs videos with no listed length (#1256, #1258: @icpryde)
- Fix **API-Key-Free** feeds getting stuck on a spinner: avatar lookups no longer use up Reddit's request limit for your session (#1220: @icpryde)
- Keep avatar and subreddit lookups on the active account, so avatars stop staying blank and follow and subscribe states are right when you have several accounts signed in (#1227: @icpryde)
- Fix **Add Account** signing in with the active account's saved API key instead of the one set in Settings (#1237: @icpryde)
- Explain what went wrong when Reddit rejects your API key during sign-in, instead of leaving a blank "{}" page (#1236: @icpryde)
- Fix **Invalid Backup** when restoring backups made on 3.7.x and earlier (#1217: @icpryde)
- Fix **Unmute Videos** swapping the sound between two playing feed videos on every frame, starting videos with sound from feeds you already left, and playing on with sound under a different fullscreen video (#1247, #1250, #1252: @icpryde)
- Fix a post's video going grey, and the video scrubber not working, after opening the OP's profile or swiping forward back into the post (#1269: @icpryde)
- Fix **Swipe Past Gallery to Navigate** only acting after you lift your finger, sometimes on the wrong thread: swiping past a feed gallery's first or last image now goes straight to your post swipes (vote, save, back, or forward) (#1271: @Thetromboneman1)
- Fix tapping a post sometimes opening a gallery post from further up the feed with **Swipe Through Feed Galleries** on (#1248: @icpryde)
- Fix **Gallery View** only playing the first video when swiping on CarPlay (CarBridge/CarCast) (#1257: @icpryde)
- Fix **Download Video** sending the first video you shared again over Messages, and clean up the downloaded copies it left behind (#1216, #1219: @icpryde)
- Reserve room for **inline comment images** up front, so comments no longer grow when the image finishes loading (#1273: @Thetromboneman1)
- Explain why a **comment** couldn't post, such as the post being removed (and where the mods' reason is), the thread being locked or archived, the parent comment being removed, or a ban, instead of "Reddit had a little hiccup" (#1275: @icpryde)
- Fix a just-posted **image comment** showing "[Unknown Image]" under the picture (#1246: @icpryde)
- Keep the newest message above the reply bar in **modmail** and message threads on iOS 26 and 27, and bring the reply bar back after a cancelled swipe-back between threads (#1228, #1234: @icpryde)
- Fix the **post composer**'s Post button turning white on Liquid Glass, the Media body editor's checkmark turning into Post as you type, and Command-Return submitting from the body editors instead of acting as Done (#1221, #1226, #1233: @icpryde)
- On Liquid Glass, keep a scrolled-away feed **search bar** hidden after swiping back from a post, and the Search tab's placeholder dim after Cancel (#1249, #1261: @icpryde)
- Fix **interactive posts**' Subscribe button doing nothing when Reddit needs your permission first, and keep Apollo's Join button and Subscriptions list in sync when a post subscribes you (#1264: @icpryde)
- Put the post header's **translation** marker after the edited pencil instead of on top of it (#1259: @icpryde)
- Keep feed avatars out of post titles that name their own author (#1218: @icpryde)
- Show old-reddit sprite **user flairs** on every row of the flair picker again (#1215: @icpryde)
- Stop **Random** and **RandNSFW** sometimes opening an empty feed that never loads (#1272: @Thetromboneman1)
- Fix tapping a multireddit's expand arrow in the Subreddits list asking to change a favorite, and style expanded multireddit rows like the rest of the list (#1229: @nunoo)
- Fix the Subreddits list's **Edit** mode putting moderator hide controls on the wrong rows and jumping the list up after Edit or Done (#1262: @icpryde)
  - Swiping a row no longer turns on Edit controls, and stars stay put in Edit mode with Subreddit List Enhancements off
- Open the multireddit editor in the Subreddits list's Edit mode again when Multireddits isn't the second section (#1267: @icpryde)
- Make **settings section headers** match across Apollo's and Apollo Reborn's settings on iOS 26 and later, in one Title Case style that follows Text Size and your theme (#1241: @IllIIllIllIllII)
- Fix **Settings Shortcuts**' Remove button not removing the shortcut (#1212: @IllIIllIllIllII)
- Make **Pixel Pals** follow the real Dynamic Island on iPhone 18 Pro and newer (#1244: @JeffreyCA)
- Fix **Open in Apollo (Legacy)** in Safari doing nothing without Link Companion installed (#1268: @Thetromboneman1)
- Stop the **Social Links** row sometimes showing Reddit's copyright footer instead of a profile's links (#1231: @icpryde)
- Stop forwarding Apollo's analytics to your **Notification Backend** when one is set; they're now always blocked (#1230: @DeltAndy123)

## [v3.8.0] - 2026-09-25

### Features

- Add **Save All Media** to save every image, GIF, and video in a Reddit gallery, Imgur album, or ImageChest post at once, from the fullscreen viewer's menus or an album's long-press menu, with a progress ring and Cancel (#1048: @IllIIllIllIllII)
  - Fullscreen images offer Save Image next to Share, and holding an image in the viewer or a feed gallery offers Copy Image and Save Image for that image instead of jumping straight to the share sheet
  - Also fixes **Download Video** when only Reddit's copy is available, **Save GIF** in the share sheet, and missing post controls on albums opened from a link in a post
- Add **Action Menus** (Interface → Menus) to reorder and hide the actions in Apollo's ••• menus and, for moderators, its moderator menus, one menu at a time with a live preview (#1131: @icpryde)
- Redesign the **Account Switcher** as a themed bottom sheet with larger avatars, Add Account and Edit at the top, and drag-to-reorder that no longer refreshes your feed (#1077: @IllIIllIllIllII)
  - Also fixes a crash when switching accounts
- Add **Automatic Backups** (Data → Backup Settings) — pick a folder in Files and your settings are backed up there every day, three days, or seven days, keeping the ten most recent automatic backups (#1060, #1148, #1152: @IllIIllIllIllII)
  - Backups now save as `.apollobackup` files with the Apollo icon, and opening one from Files asks before restoring; existing `.zip` backups still restore
- Add **Settings Shortcuts** — press and hold the Settings tab to jump straight to up to 15 settings pages, chosen and reordered under Interface → Tab Bar → Settings Shortcuts (#1150: @IllIIllIllIllII)
- Add a **Return Button** that appears beside Back after a status-bar tap takes you to the top; tap it, or the status bar again, to jump back to where you were reading, now on Liquid Glass too (#1116: @icpryde, @IllIIllIllIllII)
  - Turn the button off under Interface → Display & Navigation; the second status-bar tap keeps working either way
- Rework **Hidden & Deleted** into a profile row that opens one combined feed of archived posts and comments, labeled Hidden, Removed, or Deleted, with inline images and swipeable albums (#1137: @IllIIllIllIllII)
- Add **Profile Picture Shape** (Interface → Display & Navigation) to show profile pictures as Full, Circle, or rounded Square across posts, comments, messages, the profile tab, and the Account Switcher (#1136: @IllIIllIllIllII)
- Extend **Immersive** profile artwork behind the status and navigation bars with a wider crop and smoother fade, and long-press a profile banner to view it fullscreen and save it (#1186: @IllIIllIllIllII)
- Play GIF and video tiles silently in **Gallery View**'s grid while they're on screen, with separate **Play Videos in Gallery View** and **Play GIFs in Gallery View** switches (Media → Browsing, on by default) (#1142: @icpryde)
- Speed up opening and closing **images and albums** — albums zoom straight out of the feed thumbnail like single images, the background fades as you swipe media away, and closing an album returns the feed carousel to the last image you viewed (#1143: @IllIIllIllIllII)
- Smooth out scrolling through **video-heavy feeds** — playing videos take far less of the app's time, and the new **Smoother Video Scrolling** switch (Posts & Feeds → Feed, on by default) prepares players in the background and lets video posts draw without stalling the scroll (#1168: @icpryde)
- Keep unsent **Chat** drafts in modern Direct Chat, saved per account and conversation and restored when you come back (#1207: @Thetromboneman1)
- Add **Swipe Tab Bar to Navigate** (Interface → Tab Bar, Liquid Glass, off by default) to swipe the tab bar back and forward again in place of the native drag-to-switch-tabs gesture; takes effect after relaunching (#1075: @DeltAndy123)
- Add **Confirm Favorite Changes** (Subreddits → Favorites, off by default) so the star on the Subreddits list asks before adding or removing a favorite (#1173: @nunoo)

### Fixes

- Fix a **startup crash loop** after adding an account while Reddit is rate-limiting; an unexpected listing response now fails like any other load (#1147: @icpryde)
- Fix a crash on launch or when switching accounts after changing your **Reddit password**; Apollo now tries to recover the expired session and asks you to sign in again if it can't (#1200: @IllIIllIllIllII)
- Fix crashes loading older comments in **Live Update** mode and choosing Open in Safari on a shared GIF or other downloaded media (#1171: @IllIIllIllIllII)
- Fix a crash when touching and holding a post while the feed scrolls (#1193: @icpryde)
- Fix a crash tapping **Cancel** on a subreddit search with results on non-Liquid-Glass builds (#1133: @icpryde)
- Bring back **Copy with Account** in Copy Widget Setup Code, lost in 3.7.1, so Home and multireddit widgets can use your account again (#1195: @icpryde)
- Fix **Gallery View** hiding its first row of tiles under the navigation bar since 3.7.1, and its spinner staying up after changing the filter while it loads (#1140, #1194: @icpryde)
  - Holding a video in the viewer opens Save/Share without letting go, and dragging down with that sheet open no longer leaves the viewer black and unresponsive
- Fix the Liquid Glass **feed search bar** springing back open after you scroll it away, staying pinned when you scroll right after cancelling a search, and the Hard header style cutting off the top of the field (#1130, #1146: @icpryde)
  - Collapsing a comment no longer jumps the thread or flashes a band across the top, Find in Comments swaps its buttons smoothly, and a cancelled swipe-back keeps the search field's glass
- Keep the **Settings** search field below the title while searching on Liquid Glass instead of sliding up over it (#1156: @icpryde)
- Make **Apollo Reborn settings** follow Apollo's Text Size and match the native rows' font weight and text colors, including the softer gray in Pure Black mode (#1165: @IllIIllIllIllII)
- Fix Apollo Reborn settings screens stuttering or refusing to scroll back up, footer text drawing over the rows above it, and the list shifting after a swipe back (#1170: @icpryde)
- Soften the **row highlight** when you tap a row — stock themes use Apollo's original gray again and custom themes a lighter tint of their accent (#1166: @IllIIllIllIllII)
- Fix **subreddit list editing** — favorite stars stay aligned, long names stop short of the star, confirmation buttons stay tappable, rows no longer stay highlighted, and removals animate smoothly (#1174: @IllIIllIllIllII)
- Keep the header visible while editing the subreddit list with **Hide Header on Scroll** on, and bring the header and tab bar back as soon as you tap the status bar (#1120: @IllIIllIllIllII)
- Fix a brief stall when scrolling back down right after reaching the top of a post, and a stutter where Hide Header on Scroll kept hiding and revealing the header (#1119: @IllIIllIllIllII)
- Make the **Posts** tab scroll to the top and then go back on profiles, trophies, multireddits, and posts opened from a profile, like it does on feeds (#1153: @IllIIllIllIllII)
- Fix a cancelled forward swipe erasing your navigation history, so swiping forward again reopens the page (#1128: @IllIIllIllIllII)
- Reopen **Floating Post Tabs** on the comment sort you left them on, Live Update included, instead of the default sort (#1125: @icpryde)
- Fade a newly **posted comment** into the thread with its avatar and flair already in place, instead of the thread jumping and the avatar popping in afterwards (#1196: @icpryde)
- Fix collapsing a comment thread sliding its replies down before the comments below move up (#1180: @IllIIllIllIllII)
- Keep the **comment age** visible next to long usernames, which now truncate instead (#1162: @IllIIllIllIllII)
- Keep recovered **deleted comments** readable when Apollo switches between light and dark mode while the thread is open (#1206: @Thetromboneman1)
- Fix feed usernames drifting right, leaving a growing gap after "by", each time you came back to the feed from a post with Translate Post Titles on (#1208: @icpryde)
- Fix **rich link cards** overlapping a post's details and vote buttons once they finish loading, in feeds and comment threads, including while you scroll (#1191: @IllIIllIllIllII)
- Fix the composer's **GIF** button staying over username and subreddit suggestions, and the formatting toolbar sitting partly behind the keyboard on iOS 27, on non-Liquid-Glass builds (#1164: @IllIIllIllIllII)
- Fix a **Chat** conversation you opened from the Inbox turning unread again, badge included, after a refresh when Use Modern Reddit Chat is on (#1141: @icpryde)
- Fix double-tapping the **Search** tab sometimes not opening the keyboard (#1190: @IllIIllIllIllII)
- Show the gallery counter in its usual top-right spot on the **iPhone 18 Pro** and Pro Max instead of centered (#1189: @IllIIllIllIllII)
- Fix **Bark Notifications** showing Bark's own icon when your app icon has no Bark artwork; they fall back to the default Apollo icon instead (#1204: @Thetromboneman1)
- Turn **Swipe Up for Comments** off by default (Media → Browsing); if you already switched it on or off, your choice is kept (#1134: @icpryde)

## [v3.7.1] - 2026-09-13

### Features

- Add **Hide Header on Scroll** (Interface → Tab Bar) so the Liquid Glass navigation bar follows the tab bar as it hides and reappears, in both Two-Gesture and Classic scroll modes (#1079: @IllIIllIllIllII)
  - Hide Bars on Scroll, Hide Style, Hide Header on Scroll, and Scroll Behavior are separate controls now, and Hide Style, Scroll Behavior, and Header Style pick from native glass menus that show the current choice in the row
  - Gallery View honors the selected Header Style while scrolling and after the bars come back, instead of leaving an opaque strip under the navigation controls

### Fixes

- Fix **swipe navigation** feeling sluggish since 3.7.0 — pages settle with Apollo's original easing again after you lift your finger, on back, forward, and cancelled swipes (#1073: @IllIIllIllIllII)
- Fix the **comment jump button** stalling on the first parent comment since 3.7.0 — consecutive taps advance again without scrolling past the current comment first, and long-press to jump back uses the corrected position (#1094: @IllIIllIllIllII)
- Fix posts opened from **Community Highlights**, deep links, Recently Read, Floating Post Tabs, and other `apollo://` routes ignoring the subreddit's suggested sort and your Remember Post Sort and Remember Subreddit Sort choices — they now open on the same comment sort a feed tap would (#1102: @icpryde)
- Fix several **crashes**: opening 3.7.0 on TrollStore and other ElleKit installs, a profile page still loading when you switch accounts or refresh, expanding or collapsing a multireddit in the subreddit list, and the notification fetcher reading settings that had just been replaced (#1089: @IllIIllIllIllII)
  - Classic (non-glass) builds running under LiveContainer no longer mistake themselves for Liquid Glass builds, the suspected cause of crashes opening search, settings, posts, and subreddits there
- Keep **Liquid Glass** builds from crashing when a feed element's bitmap can't be created, seen when tapping the Posts tab to return to the top of a long Popular feed; the element is left blank instead (#1099: @icpryde)
- Fix **Keep in Floating Tab** and the other Apollo Reborn rows in the legacy ⋯ sheet crashing the app when a third-party menu tweak such as Translomatic is installed (#1076: @icpryde)
- Fix **videos going quiet** after rotating the phone with the fullscreen viewer open, and stop a second video under the viewer from starting its own audio (#1080: @icpryde)
- Fix **Add to Multireddit** reporting "Error adding to multireddit" even though the subreddit was added, and the multireddit's subtitle lagging until the next refresh (#1081: @icpryde)
- Keep the Liquid Glass action pill **expanded by default** again — collapsing it into the ⋯ is now the opt-in **Collapse Navigation Actions** switch (Interface → Display & Navigation), and **Center Title Between Buttons** is back for the expanded layout (#1105: @IllIIllIllIllII)
  - Titles stay centered unless the expanded actions need the room, the pill no longer flashes when the subreddit picker opens or closes, and a startup recursion on the always-expanded path is fixed
- Restore **Hidden** as a **Header Style** option on Liquid Glass — it removes the top scroll-edge effect without adding a blur, and existing Hidden preferences and backups work again (#1074: @IllIIllIllIllII)
- Fix the Liquid Glass tab bar popping open and snapping back on iOS 27 when a **Two-Gesture** reveal starts with the Left or Right hide style (#1078: @IllIIllIllIllII)
- Show the **+N new-comment count** on Community Highlights again after a refresh (#1098: @IllIIllIllIllII)

## [v3.7.0] - 2026-09-11

### Features

- Add **Floating Post Tabs** (Posts & Feeds → Floating Tabs, off by default) — keep up to five posts open as draggable bubbles from any post or feed ⋯ menu, and tap one to land exactly where you left off (#984, #1061: @icpryde)
  - Bubbles snap to the screen edges, tuck away when dragged past them, stack magnetically, and hold-to-preview the post; drop one on the ✕ to close it
  - Match threads wear the two teams' crests on their bubble, and two text posts from the same subreddit get a big letter each so they don't look like twins
- Add a **Feed Shortcuts** screen (Features → Subreddits) with Classic, Circle, Tinted, Soft Tile, and Solid Tile icon styles, Rows, Grid, Side-by-Side, and Icon Dock layouts, a live preview, and visibility toggles for Popular, All, and Moderator Posts (#988: @IllIIllIllIllII)
- Add a **Subreddit Sections** screen (Features → Subreddits) — give followed users their own FOLLOWING section with **Separate Followed Users**, drag Favorites, Multireddits, Moderator, and Following into any order, and watch a pinned live preview follow every change (#997, #1020: @icpryde)
  - Subreddit List Enhancements, Modern Subreddit Dividers, and Hide Multireddit Descriptions move here, and the A–Z index stays visible and themed with Enhancements off
- Add **Per-Account Favorites** and **Sort Favorites Alphabetically** (Subreddits → Favorites), so each account can keep its own subreddit favorites and keep them in A–Z order (#1017, #1042: @IllIIllIllIllII)
- Add Fade, Down, and Off styles to **Hide Bars on Scroll** for the Liquid Glass tab bar alongside Left and Right, plus a **Scroll Behavior** picker that restores Apollo's Classic one-gesture hide next to the Two-Gesture default (#972: @IllIIllIllIllII)
  - Interface settings regroup into Tab Bar and Display & Navigation, and Profile Layout opens straight from the Apollo Reborn hub
- Rework **Liquid Glass navigation** around a collapsible action pill — the ⋯ button expands into translate, moderator, sort, and more actions, so titles stay centered and stop resizing between screens (#1035, #1047: @IllIIllIllIllII)
  - Navigation buttons match the back button and title, moderator controls turn a brighter green with readable menu text, the pill collapses while subreddit search is open, and a cancelled swipe-back no longer jumps the page
  - Replaces the Center Title Between Buttons setting with automatic placement; standard builds keep their expanded actions
- Replace the Liquid Glass **feed search bar** with the native glass pill — it activates in place, compresses as you scroll, and reveals on a pull at the top, fixing the feed sliding under the field and the bar floating detached after cancel (#1002, #1026: @icpryde)
  - Results and the query survive opening a post, the quick-switcher's autocomplete highlight stays legible on near-white accents, and the bar is in place from the first frame when a feed re-appears at its top
  - Tapping the Posts tab scrolls to the top and a second tap returns to the subreddit list, including from followed-user profiles (#1021, #1040: @IllIIllIllIllII)
  - The Keep Search Bar Visible setting is retired; in-place activation is simply how glass search works now
- Add **Bold Post Titles** (Appearance → Posts) — feed post titles in Semibold for large and compact posts, every theme and theme font, Liquid Glass or legacy chrome; flips live without a relaunch (#1033: @icpryde)
- Show read state on **Community Highlights** — unread dots, a New badge for posts under 24 hours old, a theme-colored +N count for comments added since your last visit, and dimmed titles once a highlight is read (#1041: @IllIIllIllIllII)
- Add a live **Profile Layout** preview for Immersive, Compact, and a restored Native layout that updates as you change avatar and visibility options, with optional pinning (#1034: @IllIIllIllIllII)
  - Also fixes copying your username on Immersive and Compact layouts and removes duplicated usernames on profiles
- Add pinned live previews to **Subreddit Layout** too — a header preview for the Immersive, Compact, and Native **Header Style**, a Community Highlights preview for Full, Partial, and Off, and separate User Flair, Sidebar, Subtitle, and Description toggles that update open subreddits without reopening them (#1019: @IllIIllIllIllII)
- Add **Microsoft Translator** as a bring-your-own-key translation provider, retry Google through a second endpoint when its free one rate-limits you, and show a Translation Limit Reached notice instead of silently giving up (#998: @icpryde)
  - Moves off the shut-down default LibreTranslate instance and names dead or redirected instances instead of failing quietly
- Add a **Source** picker to the Feed and Post **widgets** — Home, Popular, All, or a subreddit — and let every widget's subreddit field take several subreddits at once, a pasted link, or a multireddit (#1051: @icpryde)
  - Copy Widget Setup Code now offers a with-account code, which is what unlocks Home and your private multireddits
- Add pinned live previews to the **Inline Media** and **Rich Link Previews** settings screens that follow every control as you scroll, with tap to pin or unpin, and let the size and Apollo AI sliders select a stop from a tap (#1022, #1023, #1025: @icpryde)
- Add **Forget Forward Swipe After Scrolling** (Posts & Feeds, off by default) so a forward swipe stops reopening a post you backed out of many posts ago; **Swipe Past Gallery to Navigate** now defaults to off (#996: @icpryde)
- Improve **Find in Comments** — the selected match stays in view while rows load in, a comma-separated query matches any of its terms, and the docked bar follows the theme (#992, #1036: @icpryde)
  - On Liquid Glass it is now the same native search bar the feed uses: it activates in place, the match count sits inside the field, and the More pill turns into up and down chevrons while a search is live
- Add nine never-released **Ultra** icons — Safari, Space Paws, Grumpy Space Paws, and sequels to Explorer of Smiles, Gorilla Gus, The Little Prince, Under the Tree, and Wish Maker — move SPCA into Ultra, and list the EverythingApplePro Icons Drop Test icon in Sekrit (#969, #971, #989: @IllIIllIllIllII)

### Fixes

- Fix Apollo **freezing** on a loading spinner or a loaded comments screen when navigating between subreddits or opening posts on iOS 26 and later (#1024: @IllIIllIllIllII)
- Fix **Gallery View** getting killed for memory on animated GIFs — GIFs now stream instead of holding every frame in RAM, and oversized stills are downsampled (#1001: @icpryde)
- Fix a launch crash when the trending-subreddits table can't be written (LiveContainer and other read-only setups), and a crash opening a feed on older iOS versions that lack ActivityKit, WeatherKit, or VisionKit (#968: @icpryde)
- Fix **Live Interactive Posts** — post-match threads render as normal text posts instead of an endless spinner, finished match threads no longer leave a hole in feed cards, the external-link confirmation works, and rotation relays out (#991, #1046: @icpryde)
  - Opening a live post from the feed hands its already-loaded widget to the thread instead of reloading it, widgets stay warm between feed and thread, and Apollo AI no longer tries to summarize the hidden fallback text under one
- Fix the in-app **Safari** browser flashing a white page while a link loads in dark mode; it stays black until content paints (#1052: @icpryde)
- Fix **Liquid Glass** top fades vanishing during tab switches, and make swipe-back track the nav bar so the title and search bar no longer snap to the previous screen the moment a swipe starts (#1018: @icpryde)
- Fix **Account Switcher** reordering quietly switching the signed-in account, plus drag handles that scrolled the page and rows that overlapped (#1011: @IllIIllIllIllII)
- Fix duplicate items in **Saved** after a pull-to-refresh (#1005: @Thetromboneman1)
- Fix the **subreddit list**'s section headers overlapping rows and labels sliding into place during the launch animation (#979: @icpryde)
- Fix a subreddit's header and Community Highlights going missing after swiping forward back into it (#1037: @IllIIllIllIllII)
- Fix the **translate globe** missing from search results under Liquid Glass (#1012: @icpryde)
- Keep **custom theme separators** themed — the comments action bar lines no longer revert to gray once the thread loads, and separators no longer reset after returning from the background (#990: @icpryde)
- Fix the **composer quick-bar** icons staying Apollo blue next to a themed GIF chip (#966, #987: @icpryde)
- Fix **Share > Copy Link** ignoring the Share Link Host setting (#970: @icpryde)
- Fix **Swipe Past Gallery to Navigate** missing real flicks on device (#974: @icpryde)
- Stop **Autoplay Inline GIFs** treating Low Power Mode as Tap to Play — Always and WiFi Only now keep GIFs animating in Low Power Mode, and Tap to Play or Never remain the battery-saving choices (#1016: @icpryde)
- Give **Show/Hide Deleted Comments** in the comments ⋯ menu custom icons that match Apollo's own artwork, and restore Apollo's original icon weight across the ⋯ menus, which the Liquid Glass menu had been downscaling (#985: @AcornElf, @icpryde)
- Fix the **Theme Manager** row in Appearance reverting to "Themes" after the Post Size sheet, and match its weight to the rows around it (#1032: @icpryde)
- Fix the oversized paragraph gaps in posts written with Reddit's fancy-pants editor, left behind when a zero-width space is stripped (#1050: @icpryde)
- Make the **Settings** search bar scroll away with the list again while staying visible on arrival, keep pull-to-search, and pad the first settings group (#975: @icpryde)
- Make the Inbox swipes track your finger, and swipe back inside a **Chat** conversation one level to the chat list instead of leaving the Inbox (#965: @icpryde)
- Show each **Chat** conversation once on the Inbox's Notifications side and open it in modern Chat instead of Apollo's legacy thread when Use Modern Reddit Chat is on, with the Inbox badge no longer counting an unread chat twice (#1038: @icpryde)
- Make the inline feed search bar usable on **Apple Vision Pro** (#978: @rebelancap)
- Center the subreddit list's A–Z index labels and keep the favorite star's touch area clear of the index (#981: @IllIIllIllIllII)

## [v3.6.0] - 2026-08-18

### Features

- Add **Gallery View** to the Home feed, Popular, All, Moderator Posts, and user profiles, with real video controls, rotation, and sort inherited from the feed you opened it from (#904: @icpryde)
  - Adds a universal "..." menu to your own profile holding Gallery View, Edit Profile, Recently Read, hidden and deleted content, and Share Profile, so the floating Edit pill and the nav-bar clock and eye icons are gone
- Add **Live Interactive Posts** so Reddit's Developer Platform posts — live match threads, games, and other custom widgets — render inline in comments and the feed instead of the "not supported on old Reddit" placeholder (#920, #939: @icpryde)
- Add a **Feed Video Scrubber** that makes an inline video's own progress bar grabbable, so you can slide to seek without opening the player (#938: @icpryde)
  - Adds **Unmute Videos in Feed** alongside it, with Never, Always, and Remember modes
- Redesign the **App Icon** picker around browsable pack cards, a daily-rotating Spotlight row, an adaptive iPad grid, and clearer selection state and haptics (#912, #941: @IllIIllIllIllII)
- Add an **Icon Appearance** menu so any icon can be pinned to its Light or Dark artwork instead of always following the device appearance (#894: @IllIIllIllIllII)
- Add **Wallpapers** to Settings for browsing and saving Apollo's Goodbye wallpaper collections for iPhone, iPad, and Mac (#947: @IllIIllIllIllII)
- Add a configurable **Share Link Host** so Copy Link, the share sheet, and Share as Image can share through Reddit, old.reddit, vxReddit, or fxreddit (#857: @JamesLautner)
- Add a **Blur NSFW Media** setting with Reddit Setting, Always, and Never options, covering mature media while leaving the post title readable (#874: @jordanearle)
- Add **Swipe Past Gallery to Navigate** so swiping past the first or last image of a feed gallery goes back or forward instead of rubber-banding (#934: @icpryde)
- Add swipe navigation between **Notifications and Chat** in the Inbox, and keep the title from sliding across when switching tabs (#900: @icpryde)
- Add **Prefer Native Images** to Comment Link Host, so comment images upload natively wherever a subreddit allows image comments and only fall back to the link host where it doesn't (#952: @icpryde)
- Add the **Right to Repair** app icon, overhaul the **Classics** Liquid Glass pack with more faithful recreations and four new icons, and refresh **Synthwave** (#888, #915, #927, #928: @IllIIllIllIllII, @bajader)
- Move **Icon-Only Tab Bar** under Settings > Interface alongside the rest of the tab bar options (#867: @JeffreyCA)

### Fixes

- Fix five crashes reported against 3.5.1 — Filters & Blocks Edit and the Tag Filters toggle, switching accounts from the Inbox, token refresh, and Liquid Glass nav titles — plus a crash on malformed multireddit responses (#864, #897: @jordanearle)
- Stop hidden scrape web views letting a Reddit video ad take over the screen while **Community Highlights**, Badge Book, Social Links, User Flair, or the sidebar load in the background (#908: @jordanearle)
- Stop the **theme crash kill-switch** disabling a custom theme after force-quits, iOS prewarm discards, or jetsams, while still tripping on a real crash loop (#923: @icpryde)
- Fix **Community Highlights** stalling at two entries when Reddit serves its bot challenge, plus the collapsed bar's excess padding and the layout snap the first time a subreddit opens (#925, #926: @icpryde)
- Fix **A–Z scrubbing** in the Subreddits list going dead mid-drag on non-Liquid-Glass builds, along with the black bands behind its section headers (#936: @icpryde)
- Fix images being cropped in multi-image **feed carousels** — every page now shows the complete picture, letterboxed in the theme's card color (#922: @icpryde)
- Fix **link previews** rendering as mojibake for pages served in a legacy charset such as EUC-KR, Shift_JIS, GB18030, or Big5 (#950: @icpryde)
- Fix **tweet previews** not rendering at all after x.com changed its guest-token flow, and show them on posts with 40 or fewer upvotes too (#873: @DeltAndy123)
- Fix **Picture in Picture** taking over for silent v.redd.it clips while Activate For is set to Unmuted Videos Only (#951: @JeffreyCA)
- Play more **sports clips** inline: add MLB's cuts-diamond CDN, restore streamain posters, and follow dubz's and streamin's split CDNs instead of assuming a single host (#929, #944: @icpryde)
- Fix Apollo's native **NSFW blur** ignoring your Reddit preference on API-Key-Free accounts, and the Search tab pill painting its light-mode color on dark themes (#866: @jordanearle)
- Fix **custom themes** greying out primary text in Pure Black Dark Mode and leaving the GIF and gallery-count pills unreadable on compact posts (#869: @DeltAndy123)
- Fix **Recently Read** opening with a black background and mis-sized stats, and apply custom theme text colors to the remaining tweak-owned settings rows that ignored them (#860: @JeffreyCA)
- Fix mature listings returning the placeholder user on **API-Key-Free** accounts configured with a custom User-Agent (#889: @Thetromboneman1)
- Fix cloud **AI Summaries** failing on newer OpenAI models, and bound streaming responses so a malformed endpoint can't exhaust memory (#887, #890: @Thetromboneman1, @jaredrossberg)
- Improve scrolling and launch smoothness by tightening shared-state synchronization and keeping cache serialization and image decoding off the critical path (#859: @ryannair05)
- Fix the **Public Sticky from Subreddit** row eating the gap above Cancel on the legacy "Notify user via..." sheet (#862: @DeltAndy123)

## [v3.5.1] - 2026-08-07

### Features

- Add **Swipe Through Feed Galleries** for paging through every image directly in a feed card, with smarter sizing and seamless fullscreen transitions, plus **Swipe Up for Comments** to open the real comments screen over fullscreen media (#805: @jordanearle)
- Expand **multireddits** with Gallery View, in-app renaming and descriptions, custom icons, and an option to hide their descriptions in the Subreddits list (#799, #837: @icpryde)
- Add approximate **vote breakdowns** for posts and author-only insights for your own comments (#802: @jordanearle)
- Replace **Scroll Edge Effect** with a clearer **Header Style** picker and add a progressive Blur option alongside the iOS 26 Soft and iOS 27 Hard styles (#843: @jordanearle)
- Add private, local-only **Crash Reports** that stay on your device unless you review and explicitly attach a sanitized report to the bug form (#824: @jordanearle)
- Add an opt-in **Apple Translate** sheet for Apollo's post and comment Translate action on supported iOS versions (#812: @DeltAndy123)
- Add full-screen **View Banner** and **View Icon** actions to subreddit headers, with tap-and-hold access to customization options (#845: @icpryde)
- Improve the **Search** tab with pull-to-refresh for subreddit discovery, reliable trending limits, and a separate Random NSFW Subreddit row (#788: @JeffreyCA)
- Improve cloud **AI Summaries** with searchable Gemini and OpenRouter model browsers, working defaults, provider attribution, and clearer service errors (#778: @jordanearle)
- Improve **Settings** discoverability with a reddit.com Web Sign-In row under Accounts & API Keys and a Theme Manager shortcut on the Apollo Reborn hub (#855: @jordanearle)
- Add gaze and pointer hover effects plus multiwindow support when Apollo runs on **Apple Vision Pro** (#759: @rebelancap)
- Add Original Apollo, Halo, Aloppo, and Pixels **Liquid Glass app icons**, while refreshing the Apollo Classic, Helios, and Jryng artwork for iOS 27 (#784, #800, #804, #819, #842: @IllIIllIllIllII)
- Make **Open Reddit Links in Apollo** more reliable by moving recommended automatic Safari routing into Link Companion and retaining manual and legacy fallback extensions (#786: @jordanearle)

### Fixes

- Improve networking and media reliability by removing avoidable stalls, bounding caches and concurrent downloads, preserving animated album media when saving or sharing, and making uploads and share-link resolution more resilient (#728: @ryannair05)
- Fix newly posted or edited **comments** appearing blank or incomplete until the thread is reopened, including missing usernames, flair, scores, and timestamps (#808: @icpryde)
- Fix major **crash and memory** regressions affecting video-heavy threads, translated or recovered comments, native video comments, and profile-tab long presses (#796, #823, #829, #844: @icpryde, @jordanearle)
- Fix **Gallery and media** issues including silent hosted videos, ignored NSFW blur preferences, iOS 27 menu crashes, frozen search-result videos, and blank or permanently compact link previews (#767, #769, #781, #789, #807: @jordanearle, @JeffreyCA, @icpryde)
- Fix **profiles, subreddit headers, and themes** flickering or laying out incorrectly, including unreadable context menus and duration pills, indistinct read posts, uneven row highlights, misaligned profile cards, stuck refresh offsets, and Pixel Pals drifting behind the Dynamic Island (#846, #848, #849, #853: @icpryde, @jordanearle)
- Fix **posting, translation, and moderation** regressions including long composer titles, an unsafe Text editor Post button, untranslated media-post bodies, poll flair, search state, long translated titles, and incorrect moderator-row routing (#780, #793, #795, #835: @jordanearle, @icpryde)
- Fix lists becoming stuck beneath the tab bar on **iOS 27** or hiding their final rows on standard builds, while smoothing legacy hide-bars transitions (#821: @jordanearle)
- Prevent account recovery and Settings Backup from triggering repeated **keychain passcode prompts** (#777: @jordanearle)

## [v3.5.0] - 2026-07-30

### Features

- Add **Gallery View** to subreddit menus for browsing photos, GIFs, and videos in a filterable waterfall grid with fullscreen paging, sorting, sharing, and media saving (#746: @icpryde)
- Revamp **Settings** with task-focused sections, unified deep-linkable search, clearer support flows, better organization, and both always-visible and pull-to-search access (#637, #695, #758: @jordanearle, @icpryde)
- Redesign **profile and subreddit headers** with immersive artwork, prominent avatars, themed stat cards, configurable New/Classic/Native densities, and much faster Social Links (#696, #697, #722, #758: @jordanearle)
- Add a **Badge Book** to profiles for browsing Reddit achievements and the restored classic Trophy Case (#689: @jordanearle)
- Add native **Reddit Polls** voting and creation behind an opt-in setting, with a confirmation step before casting irreversible votes (#643, #735: @jordanearle, @DeltAndy123)
- Add modern **Reddit Chat and Moderator Mail** for API-Key-Free accounts while letting API-key accounts choose independently between Reddit's current experience and Apollo's legacy clients (#658, #740, #750: @icpryde)
- Expand **Apollo AI Summaries** with bring-your-own-key OpenRouter, Gemini, and custom OpenAI-compatible providers plus controls for minimum post length and summary detail (#674, #687: @nickclyde, @icpryde)
- Add a universal **Open Reddit Links in Apollo** flow using the Link Companion app, so Safari links can open any sideloaded or rebranded Apollo build without the custom-scheme confirmation (#685: @jordanearle)
- Redesign the Liquid Glass **App Icon picker** with featured icons, browsable icon-pack cards, and more reliable active-icon detection on sideloaded installs (#668: @DeltAndy123)
- Enable **ProMotion** in patched IPAs and improve scrolling smoothness by reducing main-thread work across feeds, translations, previews, avatars, and Liquid Glass navigation (#724, #731: @jordanearle, @icpryde)
- Add **Hide Feed Descriptions** to compact the built-in Home, Popular, All, and Moderator rows in the subreddit list (#692: @icpryde)
- Show a live **character counter** for the 25-character Message Moderators subject limit (#751: @icpryde)

### Fixes

- Make **Imgur** images, animated media, and albums work without a personal API key, with additional fallbacks for networks where Imgur is blocked (#729: @jordanearle)
- Fix **API-Key-Free posting** so post flair opens correctly, user-flair emoji limits match each subreddit, newly posted comments show your flair, and multi-image galleries belong to the correct account (#669, #670, #733: @icpryde)
- Fix **rich link previews** reserving full-card space for image-less sites and prevent oversized preview images from overflowing the main-thread stack during row layout (#686, #741: @icpryde)
- Fix **inline comment images** shrinking after collapse and expand, and keep translated comments stable while votes update (#675, #676: @icpryde)
- Fix modern **Moderator Mail** exposing half-rendered transitions or flickering the subreddit icon while typing a reply (#749: @icpryde)
- Fix Apollo Reborn **Settings** backgrounds, cards, and separators retaining stale colors after appearance or theme changes (#734: @DeltAndy123)
- Polish **Liquid Glass navigation** by keeping titles centered between button groups, preserving edge fades during swipe-back, balancing trailing pill padding, and keeping menu controls visible throughout their morph animation (#671, #693, #730, #753: @icpryde)
- Fix the **Info Row** comment action firing a haptic or opening comments when its touch becomes a scroll gesture (#739: @icpryde)

## [v3.4.2] - 2026-07-17

### Features

- Add the **Synthwave** Liquid Glass app icon to the in-app icon picker (#663: @IllIIllIllIllII)

### Fixes

- Fix the **Reddit account** being signed out after force-quitting or backgrounding the app on sideloaded installs — the account's keychain item was written with the wrong protection class and became invisible to Apollo's own read, which then overwrote it as empty; the item is now created correctly, repaired in place on affected devices, and served from an enumeration fallback so the account survives (#677, #681, #682: @jordanearle, @DeltAndy123)
- Play more short-clip host links inline: add **streama.in** and **streamff.link** aliases and follow the moved **dubz** and **streamff** CDNs (#665: @icpryde)
- Speed up loading of the full **Community Highlights** list (#661: @icpryde)
- Fix **Video Hold Speed** staying stuck at the hold speed after scrubbing a fullscreen video (#667: @icpryde)
- Fix the **Mod Queue** filter menu anchoring to the wrong spot on Liquid Glass builds (#679: @JeffreyCA)
- Fix **Search** tab suggestion padding and the **Random Subreddit** icon's stroke weight (#680: @icpryde)
- Fix the **Apollo Classic** Liquid Glass icon on iOS 27 (#666: @IllIIllIllIllII)

## [v3.4.1] - 2026-07-15

### Features

- Add the **Apollo Classic** Liquid Glass app icon to the in-app icon picker (#660: @IllIIllIllIllII)
- Add a **Remember Post Sort** toggle in **Settings > General > Comments** that restores the comment sort you last picked for a post when you reopen it (#570: @icpryde)
- Add a **Tap to Play** mode for inline GIFs and a new **Inline Media** settings sub-screen that gathers the Inline Media Previews, Alignment, and Autoplay controls plus a new **Inline Media Size** slider (#602: @icpryde)
- Play short-clip host links — **streamff, streamin, streamain, dubz, dropr, bangr, and MLB** clips — inline as real videos with autoplay, fullscreen, mute, and PiP, just like Streamable posts (#596: @icpryde)
- Replace **Hide Bars on Scroll** with a **Left / Right / Off** picker for the collapsed Liquid Glass tab bar (#645: @icpryde)
- Make the **account switcher** and **Custom API** settings reflect each account's actual sign-in mode and credentials instead of showing one global state (#603: @icpryde)
- Add an **Info Row** settings screen to choose which post-stat icons respond to taps or the magnifier, switch detail icons between popups and compact overlays, and disable full date/time reveals (#613: @icpryde)
- Add optional separate **Light Mode** and **Dark Mode** assignments in Theme Manager, with sun/moon indicators for each theme's active appearances (#651: @jordanearle)
- Add **Hidden Content Recovery** to profiles so you can find hidden, removed, or deleted posts and comments and view archived copies when live content is gone (#633: @ostechgit)
- Enable viewing and changing **user flair** while using API-Key-Free mode (#653: @icpryde)

### Fixes

- Fix the **Reddit account** being silently wiped seconds after sign-in on devices where iCloud Keychain sync is active (#579: @ostechgit)
- Fix **inline GIF autoplay** not being honored under Never / WiFi Only for GIFs on slow hosts, paused GIFs losing their play overlay and opening the media viewer when tapped, and the Inline Media Size slider freezing or triggering swipe-back (#602, #611: @icpryde)
- Fix **Inline Media** crashes from repeated album links and leaving posts during resolution, reduce relayout lag, and show the fullscreen PiP button for inline and Markdown-linked videos (#638: @JeffreyCA)
- Remove the obsolete **"Subscribe to r/ApolloApp?"** prompt shown after a first sign-in (#614: @icpryde)
- Fix **X/Twitter links** ignoring the selected browser and always opening system Safari instead of In-App Safari when configured (#625: @icpryde)
- Fix **Color Flairs** reverting to grey with the wrong text color after returning from the background (#624: @icpryde)
- Fix **Discussion so far** AI summaries getting stuck on "Summarizing..." in Tap to Summarize mode (#610: @icpryde)
- Fix the iOS 26 **media-post composer** freezing when opening the "Text (optional)" editor (#623: @icpryde)
- Fix custom themes applying the wrong colours to separators and search fields, losing monospace in code blocks, and breaking italics with rounded fonts (#640, #648: @DeltAndy123, @jordanearle)
- Fix the **Helios Cryo Halo** Liquid Glass icon and alphabetize the Helios icon group (#617: @IllIIllIllIllII)
- Fix the anonymous install count's monthly identity and opt-out state resetting when the app is reinstalled (#612: @jordanearle)
- Fix **Translation** markers appearing at inconsistent sizes, showing for languages on the Don't Translate list, or disappearing after collapsing and reopening an original-language comment (#616, #628: @icpryde)
- Fix tapping a post's **comment count** opening at the top before jumping down, so it now lands directly at the action bar (#626: @icpryde)
- Fix **Tag Filters** double-blurring media on top of Apollo's own "tap to view" overlay when **Blur mature (18+) images and media** is enabled, including compact NSFW thumbnails (#585: @JeffreyCA)
- Improve **Recently Read Posts** so revisited posts move to the top and the screen refreshes in place when you return, while fixing stale, resurrected, or crashing rows during refresh and deletion (#632: @JeffreyCA)
- Fix bulk **Hide Read Posts** and unhide actions silently skipping 50 posts when processing more than 50 at once (#650: @icpryde)
- Fix notification-backend account registration failing when Reddit credentials were omitted from upload-task request bodies (#642: @nickclyde)
- Improve feed scrolling smoothness by reducing repeated translation, link-preview, and flair work as rows enter the viewport (#652: @icpryde)
- Fix comments flashing blank when voting or returning from the app switcher, including translated comments briefly reverting or changing height (#627: @icpryde)
- Fix long posts failing to translate and improve Apple's language detection for clearly foreign short post bodies (#629: @icpryde)
- Improve **Deleted Comments** recovery reliability and coverage, render recovered Markdown correctly, and stop row-height updates from animating against comment collapse (#630: @icpryde)
- Fix **Auto Hide Read Posts** ignoring Popular and All when **Disable in Subreddits** is enabled (#649: @icpryde)
- Fix direct Reddit images appearing as link cards instead of inline images in API-Key-Free feeds (#654: @icpryde)

## [v3.4.0] - 2026-07-08

### Features

- Replace **Theme Builder** with a redesigned **Theme Manager** in **Settings > Appearance > Theme Manager** — a unified hub with a 50-preset **Theme Gallery** (Dracula, Catppuccin, Gruvbox, Nord, Tokyo Night, and more), plus AI-generated, imported, and your own saved themes; gallery presets apply by reference and can be forked into editable copies, and a crash kill-switch preserves your last theme with one-tap re-enable (#558, #576: @jordanearle, theme presets by @harshb16)
- Add **Follow New Live Comments** for the Live Update sort — new comments pin to the top while you're at the live edge, and a floating **"N new comments"** pill lets you jump back to the newest without losing your reading position; toggle in **Settings > General** (#535: @icpryde)
- Add a **Magnify Info Row** loupe to the post stats strip — press and hold to pop up a card, then slide to pick an action (upvote, open comments, timestamp, upvote %, translate) and release to fire it; toggle in **Settings > General** (#566: @icpryde)
- Add an **Open in App** screen in **Settings > General** that consolidates all per-app deep-link toggles (Bluesky, GitHub, Steam, YouTube) and a **Default Browser** picker in one place (#547: @icpryde)
- Add a **Comment Link Host** picker in **Settings > Apollo Reborn > Media Upload Host** to post comment images as plain Imgur or Img Chest links instead of native Reddit uploads, so you can add images in subreddits that disallow media comments (#573: @icpryde)
- Improve **Apollo AI Summaries** (#532: @icpryde)
  - Tapping an idle summary card now opens it automatically once the summary is ready
  - New **Open Summaries Automatically** toggle expands cards on completion (off by default)
  - Cards reopen in the state you last left them, tracked per thread
  - JavaScript-heavy pages are retried so they summarize instead of failing, and tapping a page with nothing to summarize now shows a **"Nothing to summarize"** card
  - Cached summaries now expire after 7 days
- Extend **Share as Video** to Streamable and Redgifs link posts, showing the correct full-width poster at the true aspect ratio and including audio in exported clips (#540: @icpryde)
- Make the **Hold for Video Speed** gesture configurable in **Settings > Media** — pick any speed from 0.25× to 2× to engage while holding, or turn the gesture off, with a haptic tick the instant it engages (#545, #531: @icpryde)
- Add a **Picture-in-Picture entry button** to the fullscreen video player so you can send a video to the in-app miniplayer directly when autoplay is off (#569: @JeffreyCA)
- Add three **LGBTQ+ Liquid Glass app icons** (Pride, Progress, Trans) to the icon picker (#529: @lilacvibes)
- Add **Move Tab Bar to Bottom** for iPad in **Settings > General** to dock the iPadOS 26 floating tab bar at the bottom instead of overlapping the search bar (#557: @icpryde)
- Add a **Show Detailed Profiles** toggle in **Settings > Apollo Reborn > Media** (on by default) to revert profile pages to Apollo's compact stock layout, folding in the former "Social Links in Profile" switch (#536: @icpryde)
- Add a **Public Sticky from Subreddit** option to the moderator removal **Notify user via…** menu that posts the removal comment under the subreddit's mod-team identity instead of your own account (#537: @icpryde)
- Improve **subreddit feed search** with **Keep Search Bar in Place** on — results appear directly below the search field, the nav bar stays visible after opening a result and returning, and the subreddit header hides while searching to prevent Liquid Glass bleed-through (#534: @icpryde)
- Add **theme image sharing** to the Theme Manager — export any custom theme as a shareable QR card (a mock post preview of its colours and font) and import it back via Camera, Photo Library, or Files (#581: @icpryde)
- Add a **Colourize Vote Arrows** option to the Theme Manager so idle up/down arrows take the accent colour while a cast vote keeps Apollo's native green/blue-violet indicator (#580: @jordanearle)
- Extend the **theme accent colour** to all tweak-drawn UI — settings screens, the GIF picker, sign-in buttons, AI summaries, the follow pill, and more now follow the active theme's accent (or the stock theme's) instead of defaulting to blue, with legibility guards for near-white accents (#586: @JeffreyCA)
- Add a **Deleted Comments** settings sub-screen, a Show/Hide shortcut at the bottom of the comments ⋯ menu, and a new **Passive** mode that recovers deleted comments for a single thread on demand — switching back off when you leave — without touching the global toggle (#572: @icpryde)
- Add per-item **translation language markers** — tap a marker to toggle just that comment, post body, or feed title between translated and original, and enable a new **Tap to Translate** mode to translate only the items you tap (#564: @icpryde)
- Add **Bark Notifications** for free Apple ID sideloads — relay push notifications through the free Bark app, configured in **Settings > Apollo Reborn > Custom API**, on builds without a push entitlement (#578: @nickclyde)
- Show the **Picture-in-Picture button** in the fullscreen player for spoiler- and NSFW-tagged videos, which never autoplay inline and so were previously missing the button even with autoplay off (#584: @JeffreyCA)
- Add **Helios Liquid Glass icon variants** — eight new app icons (Helios, plus Halo, Cryo, Parallax, and Ultra combinations) for the Liquid Glass icon picker (#590: @IllIIllIllIllII)
- Add an **Anonymous Install Count** heartbeat with a new **Settings > Privacy** section — an opt-out, once-a-day beacon that reports only a monthly-rotating random token, app version, build variant, and iOS version so the project can gauge real active-user numbers without tracking anyone (#589: @jordanearle)

### Fixes

- Fix muted **Picture-in-Picture** videos pausing background music when **Enable PiP When Leaving App** is on — PiP now only claims the audio session for deliberately unmuted playback and hands it back when dismissed (#569: @JeffreyCA)
- Fix the **modmail conversation** layout under iOS 26 Liquid Glass so text no longer bleeds behind the status bar and the tab bar no longer overlaps the compose bar (#543: @icpryde)
- Fix **Hide Bars on Scroll** stuttering on legacy navigation bars before they collapse (#598: @icpryde)
- Fix converted **native menus** on Liquid Glass builds using the old fade animation instead of the iOS 26 glass morph that blooms the menu out of the tapped button (#600: @icpryde)
- Fix **Redgifs posts** on the modern `v3.redgifs.com` host showing a dead link card instead of an inline video player (#568: @icpryde)
- Fix **multi-image Img Chest album posts** producing a dead `imgur.com/a/…` link instead of an Img Chest album, and render the album cover inline in the feed (#554: @icpryde)
- Fix **Show Deleted Comments** freezing the app on heavily-moderated threads, and deleted comment text rendering larger than regular comments (#541: @icpryde)
- Fix an intermittent **crash in Show Deleted Comments** caused by two comment bodies rendering on different threads at once (#563: @nickclyde)
- Fix spurious **"REMOVED BY MOD" chips** on subreddit sidebar stats and on post and comment bylines in subreddits with author flair when Show Deleted Comments was enabled (#516: @icpryde)
- Fix **AI summary cards** rendering as a tall empty gap when reopening a thread by tapping it a second time (#544: @icpryde)
- Fix **comment avatars** intermittently failing to load — transient failures now retry with backoff, and avatars are cached to disk so revisiting a thread needs no re-downloads (#530: @icpryde)
- Fix **Share as Image** pushing the Share button off-screen on small phones when **Include Post Details** was on, and gallery posts showing as a link card instead of the image collage in that mode (#553: @icpryde)
- Fix **subreddit list rows** not showing a tap highlight when **Modern Subreddit Dividers** or **Subreddit List Enhancements** was off (#556: @icpryde)
- Fix the **user flair emoji counter** always showing `/10` instead of the subreddit's real per-template limit (#533: @icpryde)
- Improve the **Show Deleted Comments** enable warning to lead with a plain performance caution instead of implementation details (#565: @icpryde)
- Fix **Theme Manager** display glitches — ambient theming now applies in the Manager and Gallery, the search field no longer inherits the Separators override, SF Mono text is scaled to match other fonts, legacy theme names show proper spacing, and the cell label no longer reverts to "Theme" after navigating back (#580: @jordanearle)
- Fix the **Magnify Info Row loupe** popping when holding the username/subreddit line or starting a scroll near the stats row — activation now hugs the stats row and ignores swipe-like gestures (#586: @JeffreyCA)
- Fix **search result rows** staying stuck at full hero height when a link preview resolves to a compact card, leaving the small card atop a large blank gap until you scrolled away and back (#597: @icpryde)
- Fix **Bluesky link-preview cards** whose long title or body text overflowed past the card background in the feed (#577: @icpryde)
- Fix several **API-Key-Free (Web JSON) mode** reliability issues — auth cookies stay current across Reddit's rotations, stale sessions are re-harvested silently, native image uploads and the Submit Post drawer work again, and rate-limit responses are no longer mistaken for session expiry (#562: @nickclyde)

## [v3.3.0] - 2026-06-26

### Features

- Add a **Theme Builder** in **Settings > Appearance > Themes** to create, save, and manage multiple custom themes that behave like Apollo's built-in themes, including importing and exporting themes to share them (#454: @jordanearle, @icpryde)
- Add **AI Summaries** in **Settings > Apollo Reborn > Apollo AI** (off by default, iOS 26+) — generates post, discussion, and linked-article summaries entirely **on-device** using Apple's FoundationModels (#489, #491: @jordanearle, @icpryde)
  - Post summaries appear in the comments header between the title and body, and discussion summaries appear above the first comment on larger threads; summaries stream in token-by-token and are cached to disk so reopening a thread is instant
  - Includes per-type controls and a **Tap to Summarize** option that avoids auto-fetching a linked article's page until you ask for it
- New experimental **API-Key-Free Mode** in **Settings > Apollo Reborn > API Keys** to use Apollo without API keys by signing in to reddit.com directly! Supports browsing, voting, commenting, and saving. (#442: @nickclyde)
  - In this mode, images attached to comments and posts now upload straight to Reddit's own CDN instead of falling back to Imgur (#495: @nickclyde)
- Add **multi-account credentials** so each signed-in account can use its own Reddit API key (or web session) instead of sharing one, with a redesigned account switcher to add, edit, reorder, and remove accounts, and support for Reddit "Web app" confidential clients (#505: @DeltAndy123)
- Add **Picture-in-Picture** for videos and GIFs — a floating in-app miniplayer that keeps playing as you scroll through the comments (drag to reposition, swipe to hide, double-tap to resize), with optional handoff to the iOS system PiP so playback continues when you leave Apollo (#467: @JeffreyCA)
- Add **Img Chest** as a media upload host in **Settings > Apollo Reborn > Media Upload Host** for single images and albums, with thumbnails and host labels in **Manage Uploads**, the ability to delete Img Chest uploads, and an improved album viewer with share, Save All, an accurate loading percentage, and swipe-to-dismiss (#434: @icpryde)
- Revamp the **Subreddit Sidebar** to render new-Reddit's structured content above the existing markdown — community stats (subscribers and created date), a **Search by Flair** chip row that jumps straight to a flair's posts, related communities, resource links, and a table of contents (#462: @icpryde)
- Add an opt-in **Community Highlights** carousel in **Settings > Apollo Reborn > Subreddits**, showing a subreddit's pinned posts as tappable cards at the top of the feed, with tap-to-collapse, spoiler blurring, and an optional **Load All Highlights** mode that surfaces the full set of pinned posts (#463, #499: @icpryde)
- Expand **Filters & Blocks** with per-subreddit keyword and post-flair filters plus subreddit-name filtering that hides any subreddit whose name contains a word (e.g. `circlejerk`) across feeds and search (#507: @icpryde)
- Improve **Direct Chat** with inline images, GIFs, and emoji/snoomoji in message bubbles, ImgChest-backed image sending, a recipient avatar in the composer, a **Direct Chat** inbox filter with avatars on every row, and an **Inline Media in Chat** toggle in **Settings > Media** (#488: @icpryde)
- Add **Apple's on-device Translation** (iOS 18+) as a translation provider in **Settings > Translation > Primary Provider**, alongside Google and LibreTranslate (#460: @icpryde)
- Show a user's **Social Links** on their profile page (#465, #496, #498: @icpryde)
- Move **Rich Link Previews** into its own settings section with a combined Body, Comments, and Color sub-screen, and replace the preset card colors with a full color picker (grid, spectrum, sliders, eyedropper, hex) plus quick swatches, a live card preview, and exact full-fill card coloring with automatic text contrast (#504: @icpryde)
- Add **Include Link** and **Share as Video** options to **Share as Image** — attach the post's Reddit link alongside the rendered image, or export the post as a video (#484: @icpryde)
- Add **Inbox Comment Scroll** so tapping a reply in the Inbox lands on the linked comment instead of the top of the post (#457: @icpryde)
- Improve the **user flair selector** to handle old (CSS-class) and emoji-based flair systems, add a custom-emoji picker, and show clearer empty states instead of errors or walls of blank rows (#474: @icpryde)
- Show **moderator avatars** in the subreddit Mods list (#459: @icpryde)
- Add **0.75× and 1.25× playback speeds** to the fullscreen video player (#476: @icpryde)
- Add a **hold-for-2× gesture** — press and hold the right side of a fullscreen video to play at 2× while held, then release to restore the previous speed (#479: @icpryde)

### Fixes

- Replace the misleading **"Error Loading Notifications — contact developer"** alert on free-Apple-ID sideloads with a clear **Notifications Unavailable** explanation, since Apple only grants the push entitlement to paid Developer accounts, so push, watchers, and inbox alerts can never reach those builds; paid-account sideloads and App Store/jailbreak builds are detected and left untouched (#492: @federgilad)
- Make **deleted comment recovery** faster and more reliable, with cleaner labels on recovered comments and a heads-up when enabling it that comments may load slower (#418: @nunoo)
- Fix the tweak's settings screens only following the system light/dark mode instead of **Apollo's own color theme**, along with related cell coloring glitches when switching appearance (#440: @iCrazeiOS)
- Keep a profile's **avatar, banner, bio, and social links** visible even when **Show User Profile Pictures** is turned off (#487: @icpryde)
- Rework the **feed and subreddit search bar** so the navigation bar fully hides on iOS 26 instead of floating half-visible, and add an opt-in **Keep Search Bar In Place** mode in **Settings > Apollo Reborn > General** (#451: @icpryde)
- Fix **link-preview card text** showing raw HTML entities like `&amp;` (#461: @icpryde)
- Fix the **SUBREDDIT SUGGESTIONS** header overlapping the first row on the Search tab (#478: @icpryde)
- Fix the **modern subreddit list** tinting the whole navigation bar when the Home row is selected (#453: @icpryde)
- Fix the **profile-picture tab icon** greying out after opening a direct chat room from the Inbox (#458: @icpryde)
- Fix the **translation globe** spacing in the Liquid Glass navigation bar (#455: @icpryde)
- Fix **Pixel Pals** opening their menu over media, web views, and modals (#506: @icpryde)
- Hide the redundant **GIF** caption beneath inline GIFs (#464: @icpryde)
- Improve the **manual sign-in fallback** UI on older iOS versions (#480: @Alstruit)
- Fix **Hide Mod Subreddits** stripping the moderator badge and mod tools when every moderated subreddit was hidden; the Subreddits list now filters display only, leaving the app-wide moderator roster intact (#500: @icpryde)
- Restore the **follow-thread Live Activity** in the Reborn widgets so a self-hosted notification backend can render and update it again (#490: @nickclyde)
- Show the **website name** on a link card when the scraped title is only numbers, instead of a bare number like a single-page app's match ID (#503: @icpryde)

## [v3.2.0] - 2026-06-14

### Features

- New **Apollo Reborn Widgets** — nine Home Screen, Lock Screen, and StandBy widgets (Showerthoughts, Jokes, Post, Feed, Photo, Shortcuts, Apollo Actions, Calendar, and Headline) (#406: @jordanearle)
  - Most widgets read Reddit through your API key: copy a one-time setup code from **Settings > Apollo Reborn > Copy Widget Setup Code** and paste it into any widget, and the rest pick it up automatically
  - Tapping a widget opens the post or subreddit in Apollo; included in the standard build but not the no-extensions variant
- Add a **Universal OAuth Sign-In** toggle in **Settings > Apollo Reborn** (on by default) to fall back to Apollo's native sign-in if the in-app login causes trouble, and ship released IPAs with the `dystopia` and `redreader` sign-in URL schemes already registered so the shared API key works without manually editing Info.plist (#432: @JeffreyCA)
- Add a **manual sign-in fallback** for older iOS versions that can't load Reddit's login page, using an external browser and an Apollo Reborn userscript to paste a sign-in code back into Apollo (#430: @DeltAndy123; sign-in keyboard improvements by @Alstruit)
- Add a **Text Post Thumbnails** toggle in **Settings > Apollo Reborn > Media** (on by default) — text posts that embed an image now show a thumbnail with a **Text Post** badge, and tapping it opens the image in the media viewer instead of the thread (#426: @icpryde)
- Add **Hide Mod Subreddits** to remove moderated subreddits you can't leave from the Subreddits list — tap Edit, then the blue button to hide a subreddit and the green button to bring it back (#424: @icpryde)
- Show **moderator reports** as native inline sections in the post and comment action menu (#412: @JeffreyCA)
- Make the **banned-profile overlay** dismissable (#409: @JeffreyCA)
- Combine cache-clearing options into one **Clear Tweak Caches** button under a renamed **Data** section (#409: @JeffreyCA)

### Fixes

- Show the **author avatar and subreddit icon** in **Share as Image** post exports, so the image matches what you see in the app (#438: @icpryde)
- Fix several **link card glitches in feeds** — cards whose text overflowed into the post below, Bluesky posts losing their paragraph breaks, compact cards stuck at full height, and blank image areas on links whose thumbnail isn't ready yet (#427: @icpryde)
- Fix **gallery GIFs** getting stuck on a loading spinner when swiping between items in an album (#404: @JeffreyCA)
- Fix comment and post text showing a literal **`&#x200B;`** or an extra blank line at the end (#405: @JeffreyCA)
- Fix **comment scrolling freezing** in threads that contain a link to removed media, such as a deleted `v.redd.it` video (#395: @JeffreyCA)
- Fix spurious **"error :(" overlay** appearing over videos that play fine but whose preview image fails to load (#409: @JeffreyCA)
- Fix **Live Activities** not updating on secret-protected self-hosted notification backends (#411: @nickclyde)
- Fix an **installation conflict** when upgrading from some older versions (#401: @Alstruit)
- Bundle **libFLEX inside the app** so rootless jailbreak users can keep the standalone libFLEX package installed without it conflicting with Apollo Reborn (#437: @iCrazeiOS)

## [v3.1.1] - 2026-06-07

- Fix a **crash when sharing a post to Messages or Mail** from the share sheet — the system compose controller was misidentified as an Apollo composer, leaving GIF-toolbar injection timers that dereferenced the dismissed share UI and crashed (#378: @nickclyde)
- Fix **Reddit login on iOS 15** by automatically falling back to Old Reddit, and add an Old Reddit button to the auth view for users who need to switch manually (#377: @DeltAndy123)
- Fix **video controls** overlay rendering, including the AirPlay button getting clipped or misaligned (#383: @JeffreyCA)
- Fix **flair alignment** so post and user flairs no longer sit too low or clip their text (#389: @JeffreyCA)
- Fix **Color Flairs** reverting to grey or the wrong shade after returning to Apollo from the background (#391: @icpryde)

## [v3.1.0] - 2026-06-05

### Features

- Support **any custom redirect URI** for the Reddit API without patching the app's Info.plist, so custom URI schemes authenticate without the "address is invalid" error (also removes the need for LiveContainer users to patch manually) (#368: @DeltAndy123)
- Add **GLASS Icons** and **No Extensions + GLASS Icons** distribution variants that bundle the Liquid Glass icon catalog without opting into the iOS 26 UI runtime (#317: @nackerr)
- Add new **Glitched** (@bajader) and **Modern** / **Modern Alt** (@paulo1manso) Liquid Glass app icons (#353: @bajader, @paulo1manso)
- **Restore logged-in accounts** when restoring a settings backup, so reinstalling no longer requires re-authenticating each Reddit account (#331: @nickclyde)
- Add a **Subreddit List Enhancements** toggle in **Settings > Apollo Reborn Options > Subreddits** to fall back to Apollo's native list, working around misaligned rows and a broken index scrubber on some devices (#355: @JeffreyCA)
- Add a **Color Flairs** option in **Settings > Apollo Reborn Options > General** to color post and user flairs using Reddit's flair colors (#360: @icpryde)
- Add **Show Deleted Comments** to restore deleted or removed comments inline from archived copies when available (#300: @nunoo)
- Render comments with **two or more link previews** as compact cards instead of stacking full hero cards (#344: @icpryde)
- Show **feed thumbnails for text posts** that embed images but produce no native thumbnail, in both Large and Compact modes (#351: @icpryde)
- Fade and disable the comment **image/GIF buttons** when a subreddit doesn't allow that media type, instead of failing only at submit time (#356: @icpryde)
- Add a separate **Autoplay Inline GIFs** setting in **Settings > Apollo Reborn Options > Media** to control inline GIF autoplay independently of Apollo's native Autoplay GIFs/Videos setting (#365: @JeffreyCA)
- Ship an Apollo-Reborn **userscript** and an **"Open in Apollo" Shortcut** recipe as app-independent ways to open Reddit links in Apollo from any browser, handy for the no-extensions variant (#307: @nickclyde)

### Fixes

- Fix the bundled **"Open in Apollo" Safari extension**, which stopped opening links on sideloaded builds — its default "Automatic" mode redirected through `openinapollo.com`, whose auto-open only works for the App Store build. It now redirects straight to `apollo://` and handles `/s/` share links (#307: @nickclyde)
- Fix the bundled **"Open in Apollo" share-sheet action** so it opens Reddit links in Apollo from **any** browser (Chrome, Firefox, Edge, Brave…), not just Safari, replacing a deprecated call that iOS 18+ refused to run. On iOS 26 the extension only launches if your installer sets the appex main-binary flag — **AltStore/SideStore** do, **Sideloadly/Feather** don't, where the Shortcut remains a signer-independent fallback (#307: @nickclyde)
- Fix **Recently Read** showing no posts after a Reddit API change (#341: @JeffreyCA)
- Fix inline **Reddit GIFs in comments** staying frozen instead of autoplaying until collapsed/expanded or refreshed (#349: @icpryde)
- Fix inline **GIFs not autoplaying on cellular** when Autoplay GIFs/Videos is set to Always (#347: @JeffreyCA)
- Fix the inline **video play button** missing on post-body Reddit videos and a clipped AirPlay icon (#350: @icpryde)
- Fix laggy **subreddit header** scrolling and incorrect handling on non-subreddit feeds (#339: @JeffreyCA)
- Fix **Share as Image** not opening under the iOS 26 native action menu (#335: @icpryde)
- Fix the **Rich Link Previews – Body** setting having no effect and following the Comments setting instead (#329: @nickclyde)
- Fix a crash in the banned-profile hook (#326: @JeffreyCA)
- Fix a crash when navigating into comments from a dangling host pointer in inline image cleanup (#362: @JeffreyCA)

## [v3.0.0] - 2026-05-29

### Features

- Post **GIFs in comments**: a new **Gif** button in the compose toolbar opens a built-in Giphy browser (trending + search) and uploads selected GIFs natively to Reddit (#276: @icpryde)
    - Requires a free Giphy API key — set it in **Settings > Custom API > API Keys > Giphy API Key**. See the in-app **Giphy & ImgChest API Key Setup** guide for instructions (#285: @icpryde)
    - Inline playback honors **Settings > General > Autoplay GIFs/Videos** with a static cover + play overlay when paused
- Add **Image Chest** inline album support: bare Image Chest links show the first image inline and open an in-app album viewer with tap-to-hide controls, idle auto-hide, and per-image pinch zoom (#241: @icpryde)
    - To set up Image Chest, create an account at https://imgchest.com, generate an API token at https://imgchest.com/profile/api, and paste it into **Img Chest API Key** under **Settings > Custom API > API Keys**
- Add **Subreddit Headers**: view subreddit banners and display icons on subreddit pages, with optional tap-to-set custom local images that can be reset anytime in Settings (#266: @jordanearle, @icpryde)
- Compact **u/username** and **r/subreddit** cards in rich link previews show avatar/icon, display name, member count, and an about snippet, with long-press peek into the native profile/community view (#262: @icpryde)
- Long-press peek now works on usernames and subreddit links in threads and comments (#262: @icpryde)
- Show **banned profile state** with a dead Snoo overlay on user profiles, and surface comment author hints for banned/suspended users (#271, #278: @icpryde, @jordanearle)
- Add **editable user flair text** support to Apollo's flair selector (#255: @nunoo)
- Rich link previews now support translation alongside the rest of post and comment content (#262: @icpryde)
- Subreddit list (Modern mode) polish (#262: @icpryde)
- Add **41 new Liquid Glass icon variants** by @jryng under a new **New Variants** group, plus new **Aperture Science** and **ApollOS** icon sets by @bajader, and reorganize the in-app App Icon picker into groups to reduce clutter (#287, #254: @DeltAndy123, @jryng, @bajader)
- Add **Inline Media Alignment** option in **Settings > Custom API > Media** to left-align, center, or right-align inline images that don't fill the full content width (#273: @lampemw)
- Rename **Custom API** to **Apollo Reborn Options** in Settings, polish the **Thanks To** screen with maintainer/code/icon & design groupings sourced from `contributors.json`, and add an **Apollo Reborn Subreddit** row that opens r/ApolloReborn in-app (#294: @icpryde)
- **Mask API keys** in Custom API settings: Reddit, Reddit Secret, Imgur, Img Chest, and Giphy fields show dots when idle and reveal only while editing (#276: @icpryde)
- Add **Buy Us a Coffee** screen in Settings with maintainer links, and move Apollo's original **Tip Jar** to **Settings > About** above **What's New** (#294: @icpryde)

### Fixes

- Fix scroll freeze / loading-spinner lockup while scrolling threads with rich link previews (#262: @icpryde)
- Fix comment layout shifting around as user avatars load in (#262: @icpryde)
- Replace placeholder filler text in rich link previews with skeleton loading bars, and reduce flicker when previews reappear (#262: @icpryde)
- Fix a stray translucent star/blob on rich link previews when using Share as Image (#262: @icpryde)
- Fix visionOS (Vision Pro) use-after-free crash on multireddits (#270: @rebelancap)
- Fix X and Edit buttons touching the top of the account switcher popup on Liquid Glass (#275: @lampemw)
- General stability improvements around rapid subreddit navigation and image loading (#262, #266: @icpryde, @jordanearle)
- Smoother scrolling through threads with lots of rich link previews (#262: @icpryde)
- Keep user profile cards and peek previews up to date when an account is suspended or banned (#278: @jordanearle, @icpryde)
- Fix launch crash when opening a banned user's profile (#276: @icpryde)
- Fix crash on Reddit link previews in some comment threads (#276, #280: @JeffreyCA, @icpryde)
- Fix Reddit-hosted GIFs stopping animation after leaving and returning to a thread (#276: @icpryde)
- Fix Giphy GIFs posted from Apollo not rendering in the official Reddit iOS app (and showing a "image was probably deleted" placeholder when editing in Apollo) (#289: @icpryde)
- Fix Compact link preview cards growing to hero size and overlapping the next comment after voting on a comment that contains a link (#290: @icpryde)

## [v2.14.0] - 2026-05-20

### Features

- **Notification Backend** support (requires paid Apple Developer account): point Apollo at your own forked self-hosted [apollo-backend](https://github.com/nickclyde/apollo-backend) instance so push registrations, watchers, and inbox checks route there instead of being silently dropped. (Thanks @nickclyde!)
    - Configure in **Settings > Custom API > Notification Backend** with the backend URL and optional registration token. Leave empty to keep current blocking behavior.
    - APNs delivery still requires a paid Apple Developer account on the signing side. 
- New **Reddit API Secret** field in **Settings > Custom API > API Keys** so per-account Reddit credentials can be forwarded to a self-hosted notification backend that performs token refreshes server-side. Usually left empty for installed-app Reddit credentials. (Thanks @nickclyde!)

### Fixes

- Improve **Profile Picture Tab Icon** reliability across Liquid Glass tab bar refreshes, theme changes, and app foregrounding.
- Refine Liquid Glass **Hide Bars on Scroll** idle behavior with smoother re-collapse/re-expand handling and disable the idle setting on unsupported iOS versions.
- Improve performance and stability across subreddit list polish, rich link previews, and the media post composer.

## [v2.13.0] - 2026-05-19

### Features

- Add **Rich Link Previews**: first-party cards for YouTube, Reddit, GitHub, Wikipedia, Twitter/X, Bluesky, and a configurable preview card color (thanks @icpryde!)
    - Configurable for posts and comments separately between with Full, Compact, and Off in **Settings > Custom API > Media**
- Profile pages now include Reddit display name, about text, and an Edit button that opens Reddit's profile editor (thanks @icpryde!)
- New **Profile Picture Tab Icon** setting (**Settings > Custom API > Media**) that displays user profile picture in the tab bar.
- Polish subreddit list view with a custom alphabet index overlay, larger favourite-star hit targets, and a **Modern Subreddit Dividers** style (**Settings > Custom API > Subreddits**) (thanks @icpryde!)
- Liquid Glass: replace action sheets with native iOS action menus throughout the app
- Liquid Glass: add new **Sunset** app icon (thanks @bajader!), rename icons, and show icon designer names in the picker

### Fixes

- Fix user profile pictures appearing inside flair text
- Fix the media post body text editor in subreddits that do not expose Apollo's normal Text tab (thanks @icpryde!)
- Fix subreddit list view scroll position shifting after favouriting a subreddit
- Fix stale subreddit entries lingering after unfavouriting from Favourites section
- Liquid Glass: fix separators blocking alphabet in subreddit list view
- Update Custom API settings view to match app theme
- Add statsigapi.net to the blocked URL list 

## [v2.12.0b] - 2026-05-16

### Features

- Add an optional **Text** row to Media posts that opens Apollo's native Post Text editor (with Markdown toolbar) and submits the body text alongside Reddit-hosted media (thanks @icpryde!)
- Add a long-press menu on profile usernames to copy the username to the clipboard (thanks @icpryde!)
- Add single-video Reddit-hosted uploads from the media composer, including video selection, poster upload, and native hosted-video posts (thanks @icpryde!)
- Refresh user profile pictures on pull-to-refresh and add a **Clear Profile Picture Cache** action under **Settings > Custom API > Media**.
- Add **harunatsu** Liquid Glass app icon to Apollo's native App Icon picker (thanks @jordanearle and /u/harunatsu91202024!)
- Liquid Glass: new **Tab Bar Re-Expands When Idle** toggle in **Settings > Custom API > General** that re-expands the tab bar after a deliberate upward scroll or a longer idle timeout (thanks @icpryde!)
- New **Thanks To** screen under **About** section. Thank you to all the contributors who've helped make this tweak what it is ❤️

### Fixes

- Fix Reddit-hosted multi-image photo posts by submitting them as native Reddit galleries instead of Imgur albums, including the post-submit comments permalink Apollo opens after success (thanks @icpryde!)
- Fix the Photo Post composer thumbnail strip so all selected images can be reviewed with reliable horizontal scrolling before submit (thanks @icpryde!)
- Improve user avatar loading on multireddits

## [v2.11.0] - 2026-05-15

- **Liquid Glass app icons!** Apollo's native App Icon picker now ships with 4 community-designed Liquid Glass app icons that render with full iOS 26 Liquid Glass effects on the home screen
    - Requires re-patching your IPA using the updated `patch.sh` script or **Patch IPA** GitHub Action. Previously patched IPAs won't show them
    - Huge thanks to @jordanearle for figuring out the `.icon` → `Assets.car` build flow, @DeltAndy123 for the asset-rebuild tooling and tint fixes, and to @jryng, @iGerman00, and @metalnakls for the icon designs
- New **Show User Profile Pictures** toggle to display Reddit user avatars next to usernames in posts, comments, as well as in user profiles (thanks @icpryde for implementing this feature!)
    - Configure in **Settings > Custom API > Media > Show User Profile Pictures**
- Preserve typed text when submitting Reddit-hosted image comments (thanks @icpryde!)
- Remove duplicate **Hide Next Parent Button** setting; Apollo already provides this as **Show Jump Button** (thanks @icpryde!)
- Fix Pixel Pals receiving 3 food items on every launch (thanks @DeltAndy123!)

## [v2.10.0] - 2026-05-12

- New **Hide Next Parent Button** toggle in **Settings > Custom API > General** to hide the floating button in the bottom-right of comments views (thanks @icpryde!)
- Liquid Glass: **Hide Bars on Scroll** now uses native iOS 26 tab bar minimize behaviour so it collapses into the small pill on scroll-down and re-expands on scroll-up (thanks @icpryde!)
- Fix Reddit-hosted image uploads in text posts failing with a `BAD_URL` error
- Improve link-button hiding with inline media previews

## [v2.9.0] - 2026-05-11

- New **Inline Media Previews** option to render images, GIFs, and videos inline within posts and comments
    - Configure in **Settings > Custom API > Media > Inline Media Previews** (on by default)
    - Supports most animated GIFs (including GIFV), Reddit hosted videos, and Imgur images and albums
    - Thank you @icpryde for the collaboration and adding support for videos, Imgur albums, and thumbnail retrieval
- Fix Apollo bug where viewing MP4-style GIFs / GIFVs on subsequent loops would randomly freeze
- Fix rare crash issue caused by comment collapse hooks
- Liquid Glass: fix tab bar icon and label tinting so it adapts to light/dark mode and to bright/dark content behind the glass material (thanks @icpryde!)
- Liquid Glass: fix subreddit title being misaligned to the left in the navigation bar

## [v2.8.0] - 2026-05-08

- New **Image Upload Host** option to upload images directly to Reddit instead of Imgur (thanks @icpryde for the implementation!)
    - Configure in **Settings > Custom API > Media > Image Upload Host**
    - Reddit image upload is **experimental** and does not currently support multi-image or video uploads
        - Right after posting, Apollo may briefly show a generic preview icon while Reddit finishes processing the image. Pull to refresh and the real thumbnail should appear

## [v2.7.2] - 2026-05-07

- Bulk translation: add Bosnian language support (thanks @hllvc!)

## [v2.7.1] - 2026-05-06

- Bulk translation: fix post titles getting automatically translated when Auto Translate is off (thanks @icpryde!)
- Fix crash when searching for a URL in the Search tab. URL searches now return posts that link to that URL.

## [v2.7.0] - 2026-05-05

- New **Tag Filters** feature to blur NSFW and/or Spoiler posts (including titles) in feeds (thanks @icpryde for implementing this!)
    - Configure in **Settings > Tag Filters**
    - Tap a blurred post for a "View hidden post?" confirmation alert
    - Per-subreddit overrides let you toggle NSFW or Spoiler filtering for individual subreddits
- Bulk translation fixes (thanks @icpryde!):
    - Fix post body briefly flashing the original language after voting, and not reverting when toggling translation off while scrolled past the body
    - Fix comment cells being skipped when toggling translation, and translations appearing half-applied after returning to Apollo from another app
    - Fix plain multi-paragraph post bodies being skipped

## [v2.6.1] - 2026-05-01

- Fix tab bar disappearing after sharing content

## [v2.6.0] - 2026-04-30

- Bulk translation improvements (thanks @icpryde for continuing to refine this!)
    - New **Don't Translate** languages list in **Settings > Translation** to keep selected languages untranslated
    - New option to translate post titles in **Settings > Translation**
    - Various bug fixes and stability improvements
- Tap a comment or post's relative-time label (e.g. "2.8y") to show an alert with the absolute creation date and time, mirroring Apollo's existing "Edited" alert
- Liquid Glass: fix tab bar not reappearing on scrolling up when "Hide Bars on Scroll" is enabled (thanks @icpryde for the fix!)
- Liquid Glass: hide translucent status bar background strip that appears at the top of the screen when "Hide Bars on Scroll" is enabled
- Liquid Glass: fix first list row being clipped under nav bar in subreddit list view when "Hide Bars on Scroll" is enabled

## [v2.5.0] - 2026-04-28

- New bulk translation feature for comment threads and self posts (thanks @icpryde for implementing this feature!)
    - When enabled, loaded comments are translated in-place. Configure in **Settings > Translation**
    - Adds a per-thread globe toggle to switch between translated and original text in comments view
    - Supports both Google and LibreTranslate, with custom LibreTranslate URL and API key
    - Translations persist in place while voting, collapsing and expanding comments, opening previews, scrolling, and refreshing the thread
    - Preserves links while translated and leaves code or preformatted content untranslated

## [v2.4.0] - 2026-04-18

- Add option to proxy Imgur images through DuckDuckGo (Settings > General > Custom API > Media)
    - Only supports viewing single images; albums are not supported

## [v2.3.0] - 2026-04-09

- Add option to hide NSFW posts in Recently Read
- Show inline NSFW badge on post titles in Recently Read
- Use distinct placeholder thumbnails for self-posts vs link posts in Recently Read

## [v2.2.1] - 2026-03-25

- Block additional tracking and analytics URLs (thanks @Uranosphaerite!)
- Liquid Glass: fix header flicker issue in comments

## [v2.2.0] - 2026-03-20

- Add "Collapse Pinned Comments" setting to auto-collapse pinned/stickied comments
- Add "Can't sign in?" troubleshooting section
- Liquid Glass: fix blur overlay issue when viewing messages

## [v2.1.0] - 2025-03-12

- Add Steam store deep linking support (thanks @wdeezy for the contribution!)
    - To enable, toggle "Open Steam Links in App" in Custom API > General
- Update default recently read posts limit to be unlimited
- Fix share links opening in different Apollo app
- Fix Pixel Pals making dynamic island taller than expected on newer iPhone models

## [v2.0.0] - 2025-03-07

🎉 ***Massive*** update that enables Ultra features like saved categories, new app icons and Pixel Pals! This also brings new features like recently read posts and fixes for some longstanding Apollo bugs.

The Custom API settings view has also been redesigned and is now accessible directly from Settings.

**Note:** Ultra features that rely on push notifications do not work out of the box. Advanced users can optionally point the tweak at a self-hosted [apollo-backend](https://github.com/nickclyde/apollo-backend) fork (see **Settings > Custom API > Notification Backend**) — APNs delivery requires a paid Apple Developer account on the signing side.

| | | |
|:--:|:--:|:--:|
| <img src="img/settings.jpg" alt="Settings" width="200"> | <img src="img/custom.jpg" alt="Custom API Settings" width="200"> | <img src="img/recents.jpg" alt="Recently Read" width="200"> |

### Saved Categories
- To enable saved categories, set "Allow Saved Categories" in Settings > General > Other
- New "Saved Categories" section in Settings tab to edit and delete saved categories
- Fixed: Saved category names are now consistently sorted in menus
- **Note:** Saved categories are global, while saved items are tied to individual accounts

### Recently Read
- New "Recently Read" button in Profile tab to view and clear all recently read posts
- "Disable Marking Posts Read" **must be unchecked** in Settings > General > Mark Read / Hiding Posts
- **Note:** Recently read is global (not account-specific)

### Media Playback
- New "Unmute Videos in Comments" setting (Settings > General > Custom API)
    - **Default**: Default Apollo behaviour
    - **Remember from Fullscreen Player**: If you unmute a video in the fullscreen player, it stays unmuted when you navigate into comments
    - **Always**: Header videos are always automatically unmuted after opening comments 
- New "Preferred GIF Fallback Format" setting (Settings > General > Custom API)
    - Choose between GIF or MP4 when Apollo fetches certain animated images from Reddit API
    - Try setting to "GIF" if you find certain animated images get stuck with loading spinner

### Other Issues Fixed
- Interacting with Ultra features and settings no longer causes app to crash
    - "New Comments Highlightifier" can be toggled normally in Settings > General, and is removed from Custom API settings
- Fix multi-image Imgur uploads failing the first time
- Fix share links opening in webview on iOS 26
- Fix album image count label placement on newer iPhone models
- Fix "Processing img" in self-posts
- Liquid Glass: fix clipping when collapsing long comment chains
- Add support for YouTube Shorts links
- Various video playback fixes and improvements

### Pixel Pals
- Pixel Pals are now available on newer iPhone models
- Unlock hidden "Artificial Superintelligence" Pixel Pal

### App Icons & Themes
- Unlock hidden "Chumbus" theme
- Unlock all app icons, including:
    - Community Icon Pack
    - SPCA Animals Pack
    - Ultra Icons
    - <details>
      <summary>22 Sekrit Icons (click to expand)</summary>

        - Beans (Black Friday 2022)
        - Sloth-kun
        - iJustine / Wrapping Paper
        - America!
        - Super America
        - UK / Hugh Laurie
        - Yo. Jonathan Here. (TLD Today)
        - ApolloBook Pro
        - Wallpapers
        - ATP
        - Phil Schiller
        - Canada D'Eh
        - Ukraine
        - Ernest
        - Sus (Among Us)
        - Dave2D
        - MKBHD (Keith)
        - Peachy (Neon Peach)
        - Linus Tech Tips
        - Andru Edwards
        - Everything Apple Pro (Icons Drop Test)\*
        - Rene Ritchie
        - Snazzy Labs

         The "Icons Drop Test" icon does not show up in App Icons. To set, go to Settings > About, shake device, and input `everythingapplepro`.
      </details>

## [v1.4.5] - 2026-02-17

- Prevent certain crashes when Reddit API goes down

## [v1.4.4] - 2026-02-13

- Fix GIFs showing up as `Processing img <id>` in comments

## [v1.4.3] - 2026-02-12

- Fix inline Giphy GIFs not loading in comments

## [v1.4.2] - 2026-02-06

- Update default trending source to `https://jeffreyca.github.io/subreddits/trending-subriff-blended.txt`
    - Previous source has been discontinued
- Fix certain GIFs playing at 2x speed on 120Hz displays

## [v1.4.1] - 2026-01-23

- Fix certain Streamable links not loading in media view

## [v1.4.0] - 2026-01-10

- Support custom redirect URI and user agent (in Settings > General > Custom API)
- Liquid Glass: fix sort options alignment in comment view

## [v1.3.2] - 2026-01-07

- Fix crashes in Custom API settings on older iOS versions

## [v1.3.1] - 2026-01-03

- Liquid Glass UI improvements and fixes:
    - Restore long press gesture on account tab to open account switcher
    - Fix opaque nav bar background in dark mode
    - Fix dark band appearing in nav bar when scrolling
    - Fix misaligned tab labels on startup

## [v1.3.0] - 2025-12-28

- Backup and restore most Apollo and tweak settings (in Settings > General > Custom API)
    - Settings are exported as a .zip file with 2 plist files: preferences.plist (most Apollo and tweak settings) and group.plist (filters, theme settings)
    - Restoring settings **does not** restore or affect existing account logins. This means on a clean install, accounts need to be re-added manually. The backup .zip contains an accounts.txt with all account usernames for reference.
- Update Custom API Settings layout

## [v1.2.6] - 2025-11-08

- Fix video downloads failing on certain v.redd.it videos
    - Recently, Reddit started using [CMAF media format](https://developer.apple.com/documentation/http-live-streaming/about-the-common-media-application-format-with-http-live-streaming-hls) for serving video content, which Apollo does not natively support downloading for.

## [v1.2.5] - 2025-10-18

- Fix occassional crashes when scrolling on iOS 26 with Liquid Glass patch (thanks @dankrichtofen for the original implementation)
- Fix crashes when tapping share URL link buttons on iOS 26
    - Note that this is **not** a full fix. Tapping the link button now navigates to a webview on iOS 26. As a workaround, tap the inline text (see [comment here](https://github.com/Apollo-Reborn/Apollo-Reborn/issues/62#issuecomment-3247359652)).
- Fix debug logging on iOS 26

## [v1.2.4] - 2025-08-23

- Fix RedGIFs links loading without sound (again)

## [v1.2.3] - 2025-04-07

- Fix issue with Imgur multi-image uploads consistently failing. Note that multi-image uploads still fail on the first attempt but should succeed on the next attempt.
- Update Custom API settings with link to [new GitHub discussion](https://github.com/Apollo-Reborn/Apollo-Reborn/discussions/60) where you can share your own subreddit sources with others.

## [v1.2.2] - 2025-01-16

- Fix video downloads failing on certain v.redd.it videos
    - Note that the `.deb` file is significantly larger (several MB) because of new external dependencies needed to fix the issue (FFmpegKit)

## [v1.2.1] - 2024-12-19

- Custom random and trending subreddits - you can now specify an external URL to use as the source for random and trending subreddits (in Settings > General > Custom API)
    - Sources should be a plaintext file with one subreddit name per line, without the `/r/` prefix (see examples below)
    - Default trending source (data from [gummysearch.com](https://gummysearch.com/tools/top-subreddits/)): https://jeffreyca.github.io/subreddits/trending-gummy-daily.txt
    - Default /r/random source: https://jeffreyca.github.io/subreddits/popular.txt
    - New setting to customize how many trending subreddits to show
    - New setting to show a dedicated RandNSFW button
- Minor UI updates to the settings view
- URL optimizations (thanks [@ryannair05](https://github.com/ryannair05)!)

## [v1.1.8] - 2024-12-07

- Fix RedGIFs links loading without sound (thanks [@iCrazeiOS](https://github.com/iCrazeiOS)!)

## [v1.1.7b] - 2024-10-25

- Add rootless package (thanks [@darkxdd](https://github.com/darkxdd)!)

## [v1.1.7] - 2024-10-19

- Improve parsing `new.reddit.com` and `np.reddit.com` links

## [v1.1.6] - 2024-10-05

- Fix issue with share URLs not working after device locks
- Remove unused code for handling Imgur links

## [v1.1.5b] - 2024-09-18

- Fix rare crashing issue
- Include tweak version in Custom API settings view

## [v1.1.4] - 2024-08-28

- Improve share URL and Imgur link parsing (specifically URLs formatted like: `https://imgur.com/some-title-<imageid>`)
- Fix crashing issue when loading content

## [v1.1.3] - 2024-08-23

Fix issue with newer Imgur images and albums not loading properly

## [v1.1.2] - 2024-08-01

Update user agent to fix multireddit search

## [v1.1.1] - 2024-07-27

- Working hybrid implementation of "New Comments Highlighter" Ultra feature
- Add FLEX integration for debugging/tweaking purposes (requires app restart after enabling in Settings -> General -> Custom API)

## [v1.0.12] - 2024-07-25

Use generic user agent independent of bundle ID when sending requests to Reddit

## [v1.0.11] - 2024-02-27

Fix issue with Imgur uploads consistently failing. Note that multi-image uploads may still fail on the first attempt.

## [v1.0.10] - 2024-01-22

Add support for /u/ share links (e.g. `reddit.com/u/username/s/xxxxxx`).

## [v1.0.9] - 2023-12-29

- Randomize "trending subreddits list" so it doesn't show **iOS**, **Clock**, **Time**, **IfYouDontMind** all the time - thanks [@iCrazeiOS](https://github.com/iCrazeiOS)!
    - Context: There isn't an official Reddit API to get the currently trending subreddits. Apollo has a hardcoded mapping of dates to trending subreddits in this file called `trending-subreddits.plist` that is bundled inside the .ipa. The last date entry is `2023-9-9`, which is why Apollo has been falling back to the default **iOS**, **Clock**, **Time**, **IfYouDontMind** subreddits lately.

## [v1.0.8] - 2023-12-15

- Lower minimum iOS version requirement to 14.0
- Toggleable settings for blocking announcements and some Ultra settings (not fully working, see [#1](https://github.com/Apollo-Reborn/Apollo-Reborn/issues/1)). **These are the same as the previous experimental builds.**
    - All toggles are located in Settings -> General -> Custom API
    - New Comments Highlightifier shows new comment count badge, but doesn't highlight comments inside a thread
    - Subreddit Weather and Time widget doesn't seem to work (not showing or loads infinitely)

## [v1.0.7] - 2023-12-07

- Add support for resolving Reddit media share links ([#9](https://github.com/Apollo-Reborn/Apollo-Reborn/pull/9)) - thanks [@mmshivesh](https://github.com/mmshivesh)!

## [v1.0.5] - 2023-12-02

- Fix crash when tapping on spoiler tag

## [v1.0.4] - 2023-11-29

Add support for share links (e.g. `reddit.com/r/subreddit/s/xxxxxx`) in Apollo. These links are obfuscated and require loading them in the background to resolve them to the standard Reddit link format that can be understood by 3rd party apps.

The tweak uses the workaround and further optimizes it by pre-resolving and caching share links in the background for a smoother user experience. You may still see the occassional (brief) loading alert when tapping a share link while it resolves in the background.

There are currently a few limitations:
- Share links in private messages still open in the in-app browser
- Long-tapping share links still pop open a browser page

## [v1.0.3b] - 2023-11-26
- Treat `x.com` links as Twitter links so they can be opened in Twitter app
- Fix issue with `apollogur.download` network requests not getting blocked properly (#3)

## [v1.0.2c] - 2023-11-08
- Fix Imgur multi-image uploads (first attempt usually fails but subsequent retries should succeed)

## [v1.0.1] - 2023-10-18
- Suppress wallpaper popup entirely

## [v1.0.0] - 2023-10-13
- Initial release

[v4.3.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_4.3.0...v1.15.11_4.3.1
[v4.3.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_4.2.1...v1.15.11_4.3.0
[v4.2.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_4.2.0...v1.15.11_4.2.1
[v4.2.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_4.1.0...v1.15.11_4.2.0
[v4.1.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_4.0.1...v1.15.11_4.1.0
[v4.0.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_4.0.0...v1.15.11_4.0.1
[v4.0.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.9.0...v1.15.11_4.0.0
[v3.9.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.8.5...v1.15.11_3.9.0
[v3.8.5]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.8.0...v1.15.11_3.8.5
[v3.8.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.7.1...v1.15.11_3.8.0
[v3.7.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.7.0...v1.15.11_3.7.1
[v3.7.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.6.0...v1.15.11_3.7.0
[v3.6.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.5.1...v1.15.11_3.6.0
[v3.5.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.5.0...v1.15.11_3.5.1
[v3.5.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.4.2...v1.15.11_3.5.0
[v3.4.2]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.4.1...v1.15.11_3.4.2
[v3.4.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.4.0...v1.15.11_3.4.1
[v3.4.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.3.0...v1.15.11_3.4.0
[v3.3.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.2.0...v1.15.11_3.3.0
[v3.2.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.1.1...v1.15.11_3.2.0
[v3.1.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.1.0...v1.15.11_3.1.1
[v3.1.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.15.11_3.0.0...v1.15.11_3.1.0
[v3.0.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.14.0...v1.15.11_3.0.0
[v2.14.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.13.0...v2.14.0
[v2.13.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.12.0b...v2.13.0
[v2.12.0b]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.11.0...v2.12.0b
[v2.11.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.10.0...v2.11.0
[v2.10.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.9.0...v2.10.0
[v2.9.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.8.0...v2.9.0
[v2.8.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.7.2...v2.8.0
[v2.7.2]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.7.1...v2.7.2
[v2.7.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.7.0...v2.7.1
[v2.7.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.6.1...v2.7.0
[v2.6.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.6.0...v2.6.1
[v2.6.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.5.0...v2.6.0
[v2.5.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.4.0...v2.5.0
[v2.4.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.3.0...v2.4.0
[v2.3.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.2.1...v2.3.0
[v2.2.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.2.0...v2.2.1
[v2.2.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.1.0...v2.2.0
[v2.1.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v2.0.0...v2.1.0
[v2.0.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.4.5...v2.0.0
[v1.4.5]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.4.4...v1.4.5
[v1.4.4]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.4.3...v1.4.4
[v1.4.3]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.4.2...v1.4.3
[v1.4.2]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.4.1...v1.4.2
[v1.4.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.4.0...v1.4.1
[v1.4.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.3.2...v1.4.0
[v1.3.2]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.3.1...v1.3.2
[v1.3.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.3.0...v1.3.1
[v1.3.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.2.6...v1.3.0
[v1.2.6]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.2.5...v1.2.6
[v1.2.5]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.2.4...v1.2.5
[v1.2.4]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.2.3...v1.2.4
[v1.2.3]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.2.2...v1.2.3
[v1.2.2]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.2.1...v1.2.2
[v1.2.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.8...v1.2.1
[v1.1.8]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.7b...v1.1.8
[v1.1.7b]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.7...v1.1.7b
[v1.1.7]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.6...v1.1.7
[v1.1.6]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.5b...v1.1.6
[v1.1.5b]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.4...v1.1.5b
[v1.1.4]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.3...v1.1.4
[v1.1.3]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.2...v1.1.3
[v1.1.2]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.1.1...v1.1.2
[v1.1.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.12...v1.1.1
[v1.0.12]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.11...v1.0.12
[v1.0.11]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.10...v1.0.11
[v1.0.10]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.9...v1.0.10
[v1.0.9]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.8...v1.0.9
[v1.0.8]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.7...v1.0.8
[v1.0.7]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.5...v1.0.7
[v1.0.5]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.4...v1.0.5
[v1.0.4]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.3b...v1.0.4
[v1.0.3b]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.2c...v1.0.3b
[v1.0.2c]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.1...v1.0.2c
[v1.0.1]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.0...v1.0.1
[v1.0.0]: https://github.com/Apollo-Reborn/Apollo-Reborn/compare/v1.0.0
