FROM debian:trixie-slim@sha256:ab3b3c8c5159eebfca4376430132d53c4d425f869c765ecbe47177a030da575d
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates qemu-system-arm e2fsprogs dosfstools mtools && \
    apt-get clean && rm -rf /var/lib/apt/lists/*
