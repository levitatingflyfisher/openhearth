package com.openhearth.domovoi.ipc;

import android.os.SharedMemory;

oneway interface IDomovoiStreamCallback {
    void onToken(in String requestId, in String textDelta);

    void onAudioChunk(
        in String requestId,
        in SharedMemory pcmShm,
        in int byteLength,
        in int sampleRateHz
    );

    void onComplete(in String requestId, in String finalPayload, in String metadataJson);

    void onError(in String requestId, in String errorCode, in String userMessage);
}
