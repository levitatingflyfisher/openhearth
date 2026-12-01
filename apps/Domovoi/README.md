# Domovoi (`DomovoiDiscernment`)

On-phone shared local model vault and optional Cloud Assist companion for the OpenHearth fleet (`com.openhearth.domovoi`).

## Architecture

- **Two-process Android isolation:**
  - `:inference` hosts shared non-Chinese local models (`Gemma 4 E2B`, `Gemma 4 E4B`, `Moonshine-v2 Small`, `Piper VITS`, `DocTR`, `Earprint Hybrid Diarizer`, `KitchenGTCRN-Lite Dereverb`, `Elder Prosodic End-of-Turn`, `ReceiptNet-3Ch v2 Real + Z3 Solver`) with `60s` LRU idle unload and `onTrimMemory` release (`0 MB` idle).
  - Isolated network relay process handles optional user-initiated model downloads, home `Stove` LAN pairing (`port 4663`, ChaCha20-Poly1305), and opt-in Cloud Assist (OFF by default: On-Device Only).
- **Signature-locked IPC (`com.openhearth.permission.USE_DOMOVOI`):** Ghost-tier OpenHearth apps bind over AIDL + `SharedMemory` (`ashmem`) while keeping zero `android.permission.INTERNET` permission.
- **Always On-Device (`clearanceZone >= 100`):** Locked folders and vaults (Lucida Locked Folder, Folio Encrypted Vault, Bulwark Secrets) never leave this device.
- **Review Before Sending:** Auto-redaction masks saved names and number patterns (cards, SSNs, phones, emails), shows highlighted tokens, and lets the user edit or trim outbound text before sending.
