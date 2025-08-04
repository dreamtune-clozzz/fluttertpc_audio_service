// Copyright (c) 2025 Huawei Device Co., Ltd.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE_HW file.
// Based on Camera.java originally written by
// Copyright 2013 The Flutter Authors.

export enum AudioProcessingState {
  idle,
  loading,
  buffering,
  ready,
  completed,
  error,
}

export interface SessionParameter {
  type: string
  params?: string | number
}

