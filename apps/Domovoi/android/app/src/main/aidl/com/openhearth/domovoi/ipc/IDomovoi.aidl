// Zero-copy Android Binder contract for OpenHearth Domovoi Shared Local Models.
//
// - Audio PCM16 buffers and image frames travel as immutable android.os.SharedMemory
//   (ashmem) handles sealed with OsConstants.PROT_READ (no 1 MB Binder cap).
// - Ghost-tier client apps hold ZERO android.permission.INTERNET; they hold ONLY
//   com.openhearth.permission.USE_DOMOVOI (protectionLevel="signature").
// - Hard-wired Never-Leave Zones (clearanceZone >= 100) are rejected at the IPC
//   boundary for any non-local route regardless of Airlock switch state.

package com.openhearth.domovoi.ipc;

import android.os.SharedMemory;
import com.openhearth.domovoi.ipc.IDomovoiStreamCallback;

interface IDomovoi {
    int getProtocolVersion();

    String getStatusJson();

    void completeText(
        in String requestId,
        in String modelId,
        in String prompt,
        in int maxTokens,
        in int clearanceZone,
        in int routePolicy,
        in String approvalToken,
        in IDomovoiStreamCallback callback
    );

    String runLocalOcr(
        in String requestId,
        in SharedMemory imageShm,
        in int byteLength,
        in int width,
        in int height,
        in String pixelFormat,
        in int clearanceZone
    );

    float[] computeLocalEmbedding(
        in String requestId,
        in SharedMemory imageShm,
        in int byteLength,
        in String optionalTextQuery,
        in int clearanceZone
    );

    String transcribeLocalPcm16(
        in String requestId,
        in SharedMemory pcmShm,
        in int sampleCount,
        in int sampleRateHz,
        in String languageHint
    );

    void synthesizeLocalTts(
        in String requestId,
        in String text,
        in float speakingRate,
        in IDomovoiStreamCallback callback
    );

    void cancelRequest(in String requestId);

    void hintUnloadIdleModels();
}
