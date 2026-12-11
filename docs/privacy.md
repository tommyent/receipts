# Privacy and local history

The app reads history locally without changing it; SQLite is read from a temporary snapshot that includes its WAL. Prompt bodies and tool output are not copied directly into the receipt or parsed cache. There are no network calls or analytics. No local history or account configuration is packaged with the app.

**Review before sharing:** copy, save and print include task titles and project names, which can repeat what you asked an agent, including private details or secrets. Shortening paths is not secret redaction. Export destinations and clipboard/printing services are chosen by you and may sync or transmit the output.

The macOS print dialog's **Save as PDF** can add your account name in its **Author** field; review that field before sharing. The system print dialog can also request local-network permission to discover printers. Print-to-PDF works with that permission denied. The app's local-only behavior does not prevent the system from using a printer, cloud save destination or shared clipboard you choose.

See [Features](features.md#local-history) for supported history folders, cache behavior, and read limits.
