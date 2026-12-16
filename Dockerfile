FROM rust:1.93-slim-bookworm AS build
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends \
    g++ make pkg-config libssl-dev zlib1g-dev && rm -rf /var/lib/apt/lists/*
COPY Cargo.toml Cargo.lock ./
COPY src src
RUN --mount=type=tmpfs,target=/app/target \
    cargo build --locked --release -j 2 && cp target/release/relay /relay

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libssl3 zlib1g && rm -rf /var/lib/apt/lists/*
COPY --from=build /relay /relay
ENTRYPOINT ["/relay"]
