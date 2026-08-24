/*
* Copyright (c) 2024 SwanLink (Jiangsu) Technology Development Co., LTD.
* Licensed under the Apache License, Version 2.0 (the "License");
* you may not use this file except in compliance with the License.
* You may obtain a copy of the License at
*
*     http://www.apache.org/licenses/LICENSE-2.0
*
* Unless required by applicable law or agreed to in writing, software
* distributed under the License is distributed on an "AS IS" BASIS,
* WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
* See the License for the specific language governing permissions and
* limitations under the License.
*/

import { common, Context, UIAbility, WantAgent, wantAgent } from '@kit.AbilityKit';
import { avSession } from '@kit.AVSessionKit';
import { BusinessError, Callback } from '@kit.BasicServicesKit';
import { Any, Log } from '@ohos/flutter_ohos';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { SessionParameter, AudioProcessingState } from './AudioProcessingState';
import { JSON } from '@kit.ArkTS';
import { audio } from '@kit.AudioKit';
import { deviceInfo } from '@kit.BasicServicesKit';

const TAG: string = "AudioService";

export default class AudioService {

  private context: Context
  private ability: UIAbility
  private session: avSession.AVSession | null = null
  private sessionCallback: Callback<SessionParameter> | null = null
  private desktopLyricVisibilityCallback: Callback<boolean> | null = null
  private desktopLyricVisibilityListener: Callback<boolean> = (visible: boolean): void => {
    if (this.desktopLyricVisibilityCallback !== null) {
      this.desktopLyricVisibilityCallback(visible)
    }
  }
  private avMetadata: avSession.AVMetadata = {
    assetId: '0'
  }
  private isStartContinuousTask = false
  private queueItems: avSession.AVQueueItem[] = []
  private fastForwardInterval: avSession.SkipIntervals = avSession.SkipIntervals.SECONDS_10
  private mediaType: avSession.AVSessionType = 'audio'
  private desktopLyricEnabled = false
  private desktopLyricSupported: boolean | null = null
  private sessionCreation: Promise<void> | null = null
  private sessionGeneration = 0
  private pendingPlaybackState: Map<string, Any> | null = null
  private playbackStateDrain: Promise<void> | null = null
  private continuousTaskStart: Promise<boolean> | null = null
  private released = false

  // 在类属性声明部分添加
  private shuffleMode: number = 0; // 0: 正常模式, 1: 随机模式
  private originalQueue: avSession.AVQueueItem[] = [];
  private shuffledQueue: avSession.AVQueueItem[] = [];
  private currentQueueIndex: number = 0;

  constructor(context: Context, ability: UIAbility) {
    this.context = context
    this.ability = ability
    // this.createSession()
  }

  setFastForwardInterval(data: number) {
    let interval: number = data / 1000
    if (Object.values(avSession.SkipIntervals).includes(interval)) {
      this.fastForwardInterval = interval
    }
  }


  setQueueItems(queue: Map<Any, Any>) {
    try {
      const tempItems: avSession.AVQueueItem[] = []
      queue.forEach((data: Map<string, Any>, key: number) => {
        let id: string = data.get('id')
        let title: string = data.get('title')
        let album: string = data.get('album')
        let artist: string = data.get('artist')
        let genre: number = data.get('genre')
        let duration: number = data.get('duration')
        let artUri: string = data.get('artUri')
        let playable: string = data.get('playable')
        let displayTitle: string = data.get('displayTitle')
        let displaySubtitle: string = data.get('displaySubtitle')
        let displayDescription: string = data.get('displayDescription')
        let rating: string = data.get('rating')
        let extras: Any = data.get('extras')
        const description: avSession.AVMediaDescription = {
          assetId: id
        }
        if(title){
          description.title = title
        }
        if(album){
          description.albumTitle = album
        }
        if(artist){
          description.artist = artist
        }
        if(genre){
          description.displayTags = genre
        }
        if(duration){
          description.duration = duration
        }
        if(artUri){
          description.mediaUri = artUri
        }
        if (extras){
          description.extras = extras
        }
        tempItems.push({
          itemId: key,
          description: description
        })
      })
      this.session?.setAVQueueItems(tempItems);
      this.queueItems = tempItems;
    } catch (e) {
      Log.e(TAG, "AudioService setQueueItems catch " + JSON.stringify(e));
    }
  }

  setSessionCallback(sessionCallback: Callback<SessionParameter>) {
    this.sessionCallback = sessionCallback
  }

  setDesktopLyricVisibilityCallback(callback: Callback<boolean>) {
    this.desktopLyricVisibilityCallback = callback
  }

  async setMediaItem(mediaItem: Map<string, Any>) {
    try {
      let extrasMap: Map<string, string> = mediaItem.get('extras');
      if (extrasMap != null) {
        if (extrasMap.has('mediaType')) {
          this.mediaType = extrasMap.get('mediaType') as avSession.AVSessionType
        }
      }
      let id: string = mediaItem.get('id');
      let index = this.queueItems.findIndex(item => item.description?.assetId === id);
      if (index != -1 && this.queueItems.length > 1) {
        //列表首
        if (index == 0) {
          this.avMetadata.nextAssetId = this.queueItems[index+1].description?.assetId

        }
        //列表尾
        else if (index == this.queueItems.length - 1) {
          this.avMetadata.previousAssetId = this.queueItems[index-1].description?.assetId
        }
        //中间
        else {
          this.avMetadata.nextAssetId = this.queueItems[index+1].description?.assetId
          this.avMetadata.previousAssetId = this.queueItems[index-1].description?.assetId
        }
      }
      const nextAssetId: string = mediaItem.get('id')
      if (this.avMetadata.assetId !== nextAssetId) {
        // Never expose the previous track's lyric while the next lyric loads.
        this.avMetadata.lyric = ''
        this.avMetadata.singleLyricText = ''
      }
      this.avMetadata.assetId = nextAssetId
      this.avMetadata.title = mediaItem.get('title')
      this.avMetadata.mediaImage = mediaItem.get('artUri')
      this.avMetadata.artist = mediaItem.get('artist')
      this.avMetadata.duration = mediaItem.get('duration')
      this.avMetadata.skipIntervals = this.fastForwardInterval
      Log.e(TAG, "AudioService setMediaItem " + JSON.stringify(this.avMetadata));
      if (this.session != null) {
        await this.session.setAVMetadata(this.avMetadata)
        await this.session.activate()
      }
    } catch (e) {
      Log.e(TAG, "AudioService setMediaItem catch " + JSON.stringify(e));
    }
  }

  async setAVPlaybackState(mediaItem: Map<string, Any>): Promise<void> {
    if (this.released) {
      return
    }
    this.pendingPlaybackState = mediaItem
    if (this.playbackStateDrain === null) {
      this.playbackStateDrain = this.drainPlaybackStates()
    }
    await this.playbackStateDrain
  }

  private async drainPlaybackStates(): Promise<void> {
    try {
      while (this.pendingPlaybackState !== null) {
        const nextState: Map<string, Any> = this.pendingPlaybackState
        this.pendingPlaybackState = null
        await this.applyAVPlaybackState(nextState)
      }
    } finally {
      this.playbackStateDrain = null
      if (this.pendingPlaybackState !== null) {
        this.playbackStateDrain = this.drainPlaybackStates()
      }
    }
  }

  private async applyAVPlaybackState(mediaItem: Map<string, Any>): Promise<void> {
    Log.i(TAG, `aVPlaybackState mediaItem JSON  : ${JSON.stringify(Array.from(mediaItem))}`);
    let aVPlaybackState: avSession.AVPlaybackState = {}
    try {
      let playing: boolean = mediaItem.get('playing')
      if (playing) {
        aVPlaybackState.state = avSession.PlaybackState.PLAYBACK_STATE_PLAY
        //播放完成初始化进度条
      } else {
        aVPlaybackState.state = avSession.PlaybackState.PLAYBACK_STATE_PAUSE
      }

      let updatePosition = mediaItem.get('updatePosition') as number;
      let processingState = mediaItem.get('processingState') as number;
      // 不仅在播放状态下要更新卡片状态条，只要updatePosition有效都需要进行更新
      if (updatePosition != undefined) {
        aVPlaybackState.position = {
          elapsedTime: updatePosition,
          updateTime: new Date().getTime()
        }
        //播放完成初始化进度条
      } else if (processingState == AudioProcessingState.completed) {
        aVPlaybackState.position = {
          elapsedTime: 0,
          updateTime: new Date().getTime()
        }
      }

      aVPlaybackState.loopMode = mediaItem.get('repeatMode')
      if (mediaItem.has('speed')) {
        let speed: number = mediaItem.get('speed')
        aVPlaybackState.speed = speed
      }
      if (this.session == null && playing) {
        await this.createSession();
      }
      if (playing && this.session === null) {
        Log.e(TAG, 'Skip playback-state update because AVSession creation failed')
        return
      }
      Log.w(TAG, `aVPlaybackState  : ${JSON.stringify(aVPlaybackState)}`);
      await this.session?.setAVPlaybackState(aVPlaybackState)
      await this.session?.activate()
      if (playing) {
        await this.startContinuousTask()
      } else {
        await this.stopContinuousTask()
      }
    } catch (e) {
      Log.e(TAG, "AudioService setAVPlaybackState catch " + JSON.stringify(e));
    }

  }

  async startContinuousTask(): Promise<boolean> {
    Log.d(TAG, `startContinuousTask`);
    if (this.isStartContinuousTask) {
      return true
    }
    if (this.continuousTaskStart !== null) {
      return await this.continuousTaskStart
    }

    this.continuousTaskStart = this.startContinuousTaskInternal()
    try {
      return await this.continuousTaskStart
    } finally {
      this.continuousTaskStart = null
    }
  }

  private async startContinuousTaskInternal(): Promise<boolean> {
    let context = this.ability.context;
    let wantAgentInfo: wantAgent.WantAgentInfo = {
      wants: [
        {
          bundleName: context?.abilityInfo.bundleName,
          abilityName: context?.abilityInfo.name
        }
      ],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    try {
      const wantAgentObj: WantAgent = await wantAgent.getWantAgent(wantAgentInfo)
      await backgroundTaskManager.startBackgroundRunning(
        context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK,
        wantAgentObj
      )
      this.isStartContinuousTask = true
      Log.d(TAG, `Succeeded in operationing startBackgroundRunning.`)
      return true
    } catch (e) {
      const err = e as BusinessError
      this.isStartContinuousTask = false
      Log.e(TAG, `Failed to operation startBackgroundRunning. Code is ${err.code}, message is ${err.message}`)
      return false
    }
  }

  async stopContinuousTask(): Promise<boolean> {
    Log.d(TAG, `stopContinuousTask`);
    if (this.continuousTaskStart !== null) {
      await this.continuousTaskStart
    }
    if (!this.isStartContinuousTask) {
      return true
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.ability.context)
      this.isStartContinuousTask = false
      Log.d(TAG, `Succeeded in operationing stopBackgroundRunning.`)
      return true
    } catch (e) {
      const err = e as BusinessError
      Log.e(TAG, `Failed to operation stopBackgroundRunning. Code is ${err.code}, message is ${err.message}`)
      return false
    }
  }

  // 创建session
  async createSession() {
    if (this.released) {
      return
    }
    if (this.session !== null) {
      return
    }
    if (this.sessionCreation !== null) {
      await this.sessionCreation
      return
    }

    const generation = this.sessionGeneration
    this.sessionCreation = this.createSessionForGeneration(generation)
    try {
      await this.sessionCreation
    } finally {
      this.sessionCreation = null
    }
  }

  private async createSessionForGeneration(generation: number): Promise<void> {
    let createdSession: avSession.AVSession | null = null
    try {
      createdSession = await avSession.createAVSession(this.ability.context, 'SESSION_NAME', this.mediaType)
      await createdSession.setAVMetadata(this.avMetadata)
      await createdSession.activate()
      if (generation !== this.sessionGeneration) {
        await createdSession.deactivate()
        await createdSession.destroy()
        return
      }
      //监听事件
      this.setListenerForMesFromController(createdSession)
      if (deviceInfo.sdkApiVersion >= 23) {
        try {
          createdSession.onDesktopLyricVisibilityChanged(this.desktopLyricVisibilityListener)
        } catch (e) {
          Log.e(TAG, 'register desktop lyric listener catch ' + JSON.stringify(e))
        }
      }
      this.session = createdSession
      Log.i(TAG, `session create done : sessionId : ${createdSession.sessionId}`)
    } catch (e) {
      Log.i(TAG, "createSession err " + JSON.stringify(e))
      if (createdSession !== null && this.session !== createdSession) {
        try {
          await createdSession.destroy()
        } catch (destroyError) {
          Log.e(TAG, "destroy failed session catch " + JSON.stringify(destroyError))
        }
      }
    }
  }

  async getLyricCapabilities(): Promise<Map<string, boolean>> {
    const capabilities = new Map<string, boolean>()
    capabilities.set('metadataLyric', !this.released)
    capabilities.set('desktopLyric', false)
    if (this.released || deviceInfo.sdkApiVersion < 23) {
      return capabilities
    }

    try {
      capabilities.set('desktopLyric', await this.getDesktopLyricSupported())
    } catch (e) {
      Log.e(TAG, 'getLyricCapabilities catch ' + JSON.stringify(e))
    }
    return capabilities
  }

  async setLyricContent(lyric: string, singleLyricText: string): Promise<boolean> {
    if (this.released) {
      return false
    }
    if (this.session === null) {
      await this.createSession()
    }
    if (this.session === null) {
      return false
    }

    try {
      this.avMetadata.lyric = lyric
      this.avMetadata.singleLyricText = singleLyricText
      await this.session.setAVMetadata(this.avMetadata)
      return true
    } catch (e) {
      Log.e(TAG, 'setLyricContent catch ' + JSON.stringify(e))
      return false
    }
  }

  async setDesktopLyricVisible(visible: boolean): Promise<boolean> {
    if (this.released || deviceInfo.sdkApiVersion < 23) {
      return false
    }

    try {
      if (!await this.getDesktopLyricSupported()) {
        return false
      }
      if (this.session === null && visible) {
        await this.createSession()
      }
      if (this.session === null) {
        return !visible
      }
      if (visible && !this.desktopLyricEnabled) {
        await this.session.enableDesktopLyric(true)
        this.desktopLyricEnabled = true
      }
      await this.session.setDesktopLyricVisible(visible)
      return true
    } catch (e) {
      Log.e(TAG, 'setDesktopLyricVisible catch ' + JSON.stringify(e))
      return false
    }
  }

  private async getDesktopLyricSupported(): Promise<boolean> {
    if (this.desktopLyricSupported !== null) {
      return this.desktopLyricSupported
    }
    this.desktopLyricSupported = await avSession.isDesktopLyricSupported()
    return this.desktopLyricSupported
  }

  async release() {
    this.released = true
    this.sessionGeneration++
    this.pendingPlaybackState = null
    const pendingPlaybackDrain = this.playbackStateDrain
    if (pendingPlaybackDrain !== null) {
      try {
        await pendingPlaybackDrain
      } catch (e) {
        Log.e(TAG, 'wait for playback-state drain during release catch ' + JSON.stringify(e))
      }
    }

    const pendingCreation = this.sessionCreation
    if (pendingCreation !== null) {
      try {
        await pendingCreation
      } catch (e) {
        Log.e(TAG, 'wait for session creation during release catch ' + JSON.stringify(e))
      }
    }

    const currentSession = this.session
    this.session = null
    const shouldDisableDesktopLyric = this.desktopLyricEnabled
    this.desktopLyricEnabled = false
    this.desktopLyricSupported = null

    if (currentSession !== null && deviceInfo.sdkApiVersion >= 23) {
      try {
        currentSession.offDesktopLyricVisibilityChanged(this.desktopLyricVisibilityListener)
      } catch (e) {
        Log.e(TAG, 'remove desktop lyric listener during release catch ' + JSON.stringify(e))
      }
    }

    if (currentSession !== null && deviceInfo.sdkApiVersion >= 23 && shouldDisableDesktopLyric) {
      try {
        await currentSession.setDesktopLyricVisible(false)
        await currentSession.enableDesktopLyric(false)
      } catch (e) {
        Log.e(TAG, 'hide desktop lyric during release catch ' + JSON.stringify(e))
      }
    }
    this.desktopLyricVisibilityCallback = null

    if (currentSession !== null) {
      try {
        await currentSession.deactivate()
      } catch (e) {
        Log.e(TAG, 'deactivate session during release catch ' + JSON.stringify(e))
      }
      try {
        await currentSession.destroy()
      } catch (e) {
        Log.e(TAG, 'destroy session during release catch ' + JSON.stringify(e))
      }
    }

    try {
      await this.stopContinuousTask()
    } catch (e) {
      Log.e(TAG, "stop continuous task during release catch " + JSON.stringify(e))
    }
  }

  setListenerForMesFromController(session: avSession.AVSession) {
    session.on('play', () => {
      Log.i(TAG, `on play , do play task`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'play'
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback play catch " + JSON.stringify(e));
      }

    });
    session.on('pause', () => {
      Log.i(TAG, `on pause , do pause task`);
      try {
        Log.i(TAG, `on pause , do pause task`);
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'pause'
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback pause catch " + JSON.stringify(e));
      }
    });
    session.on('stop', () => {
      Log.i(TAG, `on stop , do stop task`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'stop'
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback stop catch " + JSON.stringify(e));
      }
    });
    session.on('playNext', () => {
      Log.i(TAG, `on playNext , do playNext task`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'playNext'
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback playNext catch " + JSON.stringify(e));
      }
    });
    session.on('playPrevious', () => {
      Log.i(TAG, `on playPrevious , do playPrevious task`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'playPrevious'
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback playPrevious catch " + JSON.stringify(e));
      }
    });
    session.on('fastForward', () => {
      Log.i(TAG, `on fastForward , do fastForward task`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'fastForward'
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback fastForward catch " + JSON.stringify(e));
      }
    });
    session.on('rewind', () => {
      Log.i(TAG, `on rewind , do rewind task`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'rewind'
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback rewind catch " + JSON.stringify(e));
      }
    });
    session.on('seek', (time) => {
      Log.i(TAG, `on seek , the seek time is ${time}`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'seek', params: time
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback seek catch " + JSON.stringify(e));
      }
    });
    session.on('setSpeed', (speed) => {
      Log.i(TAG, `on setSpeed , the speed is ${speed}`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'setSpeed', params: speed
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback setSpeed catch " + JSON.stringify(e));
      }
    });
    session.on('setLoopMode', (mode) => {
      Log.i(TAG, `on setLoopMode , the loop mode is ${mode}`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'setLoopMode', params: mode == 2 ? 0 : mode + 1
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback setLoopMode catch " + JSON.stringify(e));
      }
    });
    session.on('toggleFavorite', (assetId) => {
      Log.i(TAG, `on toggleFavorite , the target asset Id is ${assetId}`);
      try {
        if (this.sessionCallback) {
          this.sessionCallback({
            type: 'toggleFavorite', params: assetId
          })
        }
      } catch (e) {
        Log.e(TAG, "sessionCallback toggleFavorite catch " + JSON.stringify(e));
      }
    });
  }


  // 在类方法部分添加（在 release() 方法之前）

  // 获取随机播放模式 - 必须返回 number 类型
  getShuffleMode(): number {
    return this.shuffleMode;
  }

  // 设置随机播放模式
  // 设置随机播放模式
  setShuffleMode(enabled: number): void {
    Log.i(TAG, `AudioService setShuffleMode: ${enabled}`);
    this.shuffleMode = enabled;
    if (enabled === 1) {
      Log.i(TAG, "启用随机播放，打乱播放列表");
      this.shufflePlaylist();
    } else {
      Log.i(TAG, "禁用随机播放，恢复原始播放列表");
      this.restoreOriginalPlaylist();
    }
    Log.i(TAG, `随机播放模式设置完成，当前模式: ${this.shuffleMode}`);
  }

  // 获取下一首歌曲索引
  getNextTrackIndex(): number {
    const currentQueue = this.getCurrentQueue();
    if (currentQueue.length === 0) return 0;

    if (this.shuffleMode === 1) {
      // 随机模式：返回随机索引
      return Math.floor(Math.random() * currentQueue.length);
    } else {
      // 正常模式：返回下一首
      return (this.currentQueueIndex + 1) % currentQueue.length;
    }
  }

  // 获取上一首歌曲索引
  getPreviousTrackIndex(): number {
    const currentQueue = this.getCurrentQueue();
    if (currentQueue.length === 0) return 0;

    if (this.shuffleMode === 1) {
      // 随机模式：返回随机索引
      return Math.floor(Math.random() * currentQueue.length);
    } else {
      // 正常模式：返回上一首
      return this.currentQueueIndex === 0 ? currentQueue.length - 1 : this.currentQueueIndex - 1;
    }
  }

  // 打乱播放列表
  private shufflePlaylist(): void {
    if (this.originalQueue.length === 0) {
      this.originalQueue = [...this.queueItems];
    }

    this.shuffledQueue = [...this.originalQueue];
    // Fisher-Yates 洗牌算法
    for (let i = this.shuffledQueue.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      const temp = this.shuffledQueue[i];
      this.shuffledQueue[i] = this.shuffledQueue[j];
      this.shuffledQueue[j] = temp;
    }

    this.queueItems = this.shuffledQueue;
    this.currentQueueIndex = 0;
  }

  // 恢复原始播放列表
  private restoreOriginalPlaylist(): void {
    if (this.originalQueue.length > 0) {
      this.queueItems = [...this.originalQueue];
      this.currentQueueIndex = 0;
    }
  }

  // 获取当前播放列表
  getCurrentQueue(): avSession.AVQueueItem[] {
    return this.shuffleMode === 1 ? this.shuffledQueue : this.originalQueue;
  }

}


export interface ServiceListener {

  // onLoadChildren(): void
  //
  // onLoadItem(): void
  //
  // onSearch(): void
  //
  // onClick(): void
  //
  // onPrepare(): void
  //
  // onPrepareFromMediaId(): void
  //
  // onPrepareFromSearch(): void
  //
  // onPrepareFromUri(): void
  //
  onPlay(): void

  //
  // onPlayFromMediaId(): void
  //
  // onPlayFromSearch(): void
  //
  // onPlayFromUri(): void
  //
  // onSkipToQueueItem(): void
  //
  onPause(): void

  //
  onSkipToNext(): void

  //
  onSkipToPrevious(): void

  //
  onFastForward(): void

  //
  onRewind(): void

  //
  onStop(): void

  //
  onSeekTo(pos: number): void

  //
  // onSetRating(): void

  //循环模式
  onSetRepeatMode(repeatMode: number): void

  //
  // onSetShuffleMode(): void
  //
  // onCustomAction(): void
  //
  // onAddQueueItem(): void
  //
  // onAddQueueItemAt(): void
  //
  // onRemoveQueueItem(): void
  //
  // onRemoveQueueItemAt(): void

  //调整播放速度
  onSetPlaybackSpeed(speed: number): void

  //
  // onSetCaptioningEnabled(): void
  //
  // onSetVolumeTo(): void
  //
  // onAdjustVolume(): void
  //
  // onPlayMediaItem(): void
  //
  // onTaskRemoved(): void
  //
  // onClose(): void
  //
  // onDestroy(): void
}




function getNextTrackIndex() {
  throw new Error('Function not implemented.');
}
