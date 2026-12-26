// Copyright 2026 The Bazel Authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#import <CoreBluetooth/CoreBluetooth.h>

#if !__has_feature(objc_arc) || !defined(DARWIN_OBJC_DEFINE)
#error "Expected ARC and the objc_library define for srcs"
#endif

// Referencing the class checks framework linkage without accessing Bluetooth.
Class BluetoothManagerClass(void) { return [CBCentralManager class]; }
