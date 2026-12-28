# Encore for Mac

Turns the song playing in Spotify into a live lyric video, in a window and on your lock screen.

### [⬇ Download the latest version](../../releases/latest)

![Words from a song line flying in, linked by thin curved threads](images/lyric-video.png)
![A line filling the screen as big tilted text](images/chorus.png)

*Preview of the animation, with made-up lyrics.*

- Words fly in one at a time as they're sung, in colours from the album cover
- Repeated lines, like a chorus, fill the screen
- Plays over your lock screen while a song is on
- Opens by itself when Spotify starts playing

## What you need

- macOS 13 or later. It was made and tested on an Apple silicon Mac with macOS 27.3, and the lock screen part may not work on every version.
- The Spotify desktop app, not the web player.

## Install

1. Open the [latest release](../../releases/latest) and download **Encore-Mac.zip**.
2. Double-click the zip, then drag **Encore** into your **Applications** folder.
3. Open Encore. macOS will say it can't check the app. Click **Done**, not Move to Bin.
4. Open **System Settings > Privacy & Security**, scroll down to **Security** and click **Open Anyway**. The button is there for about an hour after step 3. Enter your Mac password if asked.
5. When macOS asks to let Encore control Spotify, click **Allow**.
6. Play a song in Spotify.

**Why the warning?** Encore is a free hobby project and isn't registered with Apple, so Apple hasn't checked it. All the code is on this page. Only continue if you're comfortable with that, and only download Encore from here.

### Start it with your Mac

Go to **System Settings > General > Login Items & Extensions**, click **+** under **Open at Login** and choose Encore.

## Using it

Encore lives in the menu bar as a small speech bubble. The lyrics open when Spotify starts playing and close when you quit Spotify. Closing the window doesn't quit Encore: choose **Show Lyrics** from the speech bubble to bring it back.

| Key | What it does |
|---|---|
| Space | Play or pause |
| ← / → | Back or forward 10 seconds |
| Cmd + ← / → | Previous or next song |
| S | Lyric video or list |
| L | Show or hide lyrics |
| Cmd + ] or [ | Show lyrics slightly earlier or later |

### Lock screen

Lock your Mac with **Control + Cmd + Q** while a song is playing. Touch ID unlocks it as usual.

**To type your password**, click the line under the player. The player moves away for 30 seconds so you can see the password box.

You can turn this off, or show your own wallpaper behind the lyrics, from the speech bubble menu.

## If something isn't right

| Problem | Try this |
|---|---|
| No "Open Anyway" button | Open Encore again, then go straight back to Privacy & Security |
| Encore can't control Spotify | In **Privacy & Security > Automation**, turn on Spotify under Encore |
| No lyrics for a song | The lyrics database may not have timed lyrics for it |
| Lyrics are early or late | Press Cmd + [ for later, or Cmd + ] for earlier. Bluetooth headphones add a small delay |
| Can't see the speech bubble | The notch may be hiding it. Open Encore again from Applications |
| Nothing on the lock screen | Check **Show on Lock Screen** is ticked in the speech bubble menu, and that a song is playing |

## Remove it

Quit Encore from the speech bubble menu, then move it from Applications to the Bin. Remove it from Login Items too, if you added it.

## Privacy

Encore has no accounts, adverts or tracking. To find lyrics, it sends the song's title, artist and length to [LRCLIB](https://lrclib.net), a free community database. It also downloads the album cover from Spotify.

## Build it yourself

Open `Encore.xcodeproj` in Xcode 15 or later and press **Cmd + R**. You don't need an Apple Developer account.

## Credits

Lock screen method from [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) by Lakr Aream (MIT licence). It uses a private part of macOS, so an update could break it. Built with help from Claude.

Encore isn't affiliated with or endorsed by Spotify or Apple.
