# Nabrila example (Flutter)

Only `lib/` and `pubspec.yaml` are kept in the repo.

1. Create a free account at <https://nabrila.com/en/login> (about a minute, no card).
2. Register an app in the dashboard and copy its `appKey` (`nbr_...`), shown once.
3. Generate the platform folders once:

   ```sh
   flutter create --platforms=android,ios .
   ```

4. Run it with your key:

   ```sh
   flutter run --dart-define=NABRILA_ENABLED=true --dart-define=NABRILA_KEY=nbr_...
   ```

Without `NABRILA_ENABLED=true` the SDK is off: no button, no recording, no
uploads. With it, tap the floating button (or shake the phone), draw, write a
note and send: you get an encrypted link to the report.
