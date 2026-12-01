# Domovoi (`DomovoiDiscernment`)

On-phone shared local model vault and Family Data Airlock companion for the OpenHearth fleet (`com.openhearth.domovoi`).

## Architecture

- **Two-process Android isolation:**
  - `:inference` hosts shared non-Chinese local models (`Gemma 4 E2B`, `Moonshine-v2 Small`, `Piper VITS`, `DocTR`) with `60s` LRU idle unload and `onTrimMemory` release (`0 MB` idle).
  - `:airlock` handles optional user-initiated model downloads, home `Stove` LAN pairing (`port 4663`, ChaCha20-Poly1305), and opt-in Cloud Assist (OFF by default).
- **Signature-locked IPC (`com.openhearth.permission.USE_DOMOVOI`):** Ghost-tier OpenHearth apps bind over AIDL + `SharedMemory` (`ashmem`) while keeping zero `android.permission.INTERNET` permission.
- **Hard-wired Never-Leave Zones (`clearanceZone >= 100`):** Lucida Locked Folder, Folio Encrypted Vault, and Bulwark Secrets never leave the device.
