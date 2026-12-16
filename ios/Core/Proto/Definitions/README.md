# Protocol definitions

These `.proto` files are copied unchanged from ESP-IDF 5.5
(`components/protocomm/proto` and `components/wifi_provisioning/proto`).
They are © Espressif Systems and licensed under the Apache License 2.0.

`../Generated/` holds the Swift code made from them with `protoc --swift_out`.
To make it again (needs `brew install protobuf swift-protobuf`), run in this folder:

```bash
protoc --swift_out=../Generated *.proto
```
