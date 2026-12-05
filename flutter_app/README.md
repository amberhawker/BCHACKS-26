# Mesh Sketch

Draw or add text on the canvas, then use **Send to** to choose how to share it:

- **Mesh broadcast:** Share an unencrypted sketch with reachable peers. The app keeps one active broadcast and sends it to new nearby peers as it discovers them.
- **Direct:** Choose a contact whose public key is available to send an end-to-end encrypted sketch.

Open **Inbox** to view and reply to sketches or add reactions. **Settings** is where you change your display name and manage your address book.

## Notifications

Android and iOS ask for notification permission when the mesh session starts. A new unseen sketch addressed to you raises a local system notification while the app or its background mesh service is alive. These are mesh-triggered local notifications, not FCM or APNs push notifications, so a fully terminated app cannot receive them until it runs again.

## Setup

Install Flutter (this repo pins 3.50.1 in `.fvmrc`).

From the repository root:

```sh
cp .env.sample flutter_app/.env
```

Fill in `DITTO_DATABASE_ID`, `DITTO_DEVELOPMENT_TOKEN`, and `DITTO_SERVER_URL` in `flutter_app/.env` with credentials from the [Ditto Portal](https://portal.ditto.live/). Use the same database on both devices. The `.env` file is ignored by Git but bundled with the app, so use development credentials only.

## Run on Android

Set up the Android SDK (API 37) and JDK 17. Connect an Android device or start an emulator, then run from the repository root:

```sh
cd flutter_app
flutter pub get
flutter devices
flutter run -d DEVICE_ID
```

Replace `DEVICE_ID` with an ID from `flutter devices`.

## Run on iOS

1. On a Mac, install Xcode and CocoaPods. Open Xcode once to finish setup, then run `flutter doctor` to check the iOS toolchain.
2. From the repository root, install dependencies and open the Xcode workspace:

   ```sh
   cd flutter_app
   flutter pub get
   (cd ios && pod install)
   open ios/Runner.xcworkspace
   ```

3. For a physical iPhone (iOS 15.6 or later), connect it by USB, unlock it, and tap **Trust** if prompted. Enable **Developer Mode** under **Settings > Privacy & Security** if your iOS version requires it. In Xcode, select the **Runner** target, open **Signing & Capabilities**, enable **Automatically manage signing**, and pick your development team. If the bundle identifier is unavailable to your team, change it to one you control.
4. Back in `flutter_app/`, run `flutter devices`, then `flutter run -d DEVICE_ID` with your iPhone's ID. For a simulator, skip the device and signing setup in step 3, run `open -a Simulator`, and use the simulator's ID instead. Use a physical iPhone for the offline mesh test.

## Try offline sync

1. Launch Mesh Sketch on two physical Android or iOS devices with internet access for initial Ditto login. Allow nearby-device and Bluetooth permissions when prompted.
2. Put the devices near each other and disconnect them from the internet. Keep Bluetooth and Wi-Fi enabled so the devices can still connect locally.
3. Draw a sketch on one device and send it as a mesh broadcast. Check the other device's Inbox for the sketch and try replying from there.

Use physical devices to test the offline mesh. For emulator development without peer-to-peer connectivity, set `DEV_ALLOW_CLOUD_PEERS=true` in `.env` to unlock the **Dev cloud peers** toggle in Settings. That's not an offline test.

## Tests

From `flutter_app/`, run `flutter analyze` and `flutter test`. The unit and widget tests can use a placeholder `.env` copied from `.env.sample`; they don't need live Ditto credentials.
