<p align="center">
  <img src="Resources/SkydiveVoice.svg" width="104" alt="声波旁的纸飞机">
</p>
<h1 align="center">To me, my skydive</h1>
<p align="center">用一句话打开 Mac 上的 Skydive 语音。中途停下来想一想，接着说就好。</p>
<p align="center"><a href="README.md">English</a> · <a href="#安装">安装</a> · <a href="#隐私与使用范围">隐私与使用范围</a> · <a href="Docs/Development.md">开发与测试</a></p>

**喊 “To me, my Skydive!”**，屏幕边缘亮起，响两声，表示本机识别到了口令。等 Skydive 自己的就绪声响起，再说任务。

**喊 “Skydive, stand down.”**，会停止当前任务并请求正常退出 Skydive。桌面主应用继续运行。想让任务继续执行，点 **手动关麦** 就好。

这是独立开发的 macOS 菜单栏工具。英文口令在 Mac 本地识别，界面支持中文和英文。使用前需要先有能正常运行的 Skydive，并具备服务使用权限。

## 安装

准备一台 Apple 芯片 Mac，安装 Xcode 开发工具，以及 Python 3.12 或 [uv](https://docs.astral.sh/uv/)。应用编译目标为 macOS 14.2 及以上。实际可用性还取决于 Skydive 自身的系统要求和界面版本。已在 macOS 27.3 SDK 和 Swift 6.4.4 下验证构建。

从仓库的 **Code** 菜单下载源码 ZIP 并解压，或克隆本仓库。进入源码目录，在终端运行以下命令。

```bash
./Scripts/setup.sh
open "dist/To me, my skydive.app"
```

首次构建需要联网。脚本会创建独立的 Python 环境，校验依赖、语音模型和许可文件，在本机生成图标与七个音效，然后编译并进行本地签名。成品已内置识别模型，运行时不需要 Python。不会安装后台服务或登录启动项。授权前建议把应用移到长期使用的位置，只留一个副本。

## 第一次使用

1. 从菜单栏波形图标打开 **口令、声光与权限**。点 **声光预览** 可体验提示音和边缘光，无需麦克风。
2. 点 **试口令**，允许使用麦克风。一次只说一句，面板会显示识别结果，测试时不会操作 Skydive。
3. 点 **结束测试**，再点 **开始监听** 或 **设置权限并开始监听**。按系统提示允许控制 Skydive。系统提供范围选择时，可只选 Skydive。通过桌面主应用唤起时，可能还需要允许自动化。
4. 说唤醒口令，听到 Skydive 自己的就绪声再说任务。工具没有静音倒计时和单轮时长上限。关麦后要继续对话，可以再说一次唤醒口令。

| 唤醒 | 停止并退出 |
| --- | --- |
| To me, my Skydive! | Skydive, stand down. |
| Skydive, on me! | Skydive, bye-bye! |
| Skydive, start! | Skydive, stop! |
| Hi, Skydive! | Goodbye, Skydive! |

每句里的 **Skydive** 都可以换成 **Skydiving**。两列分别勾选，可以只保留自己常用的几句。「更多口令」里的短句容易误触，默认关闭。

在[加噪合成语音测试](Docs/Development.md#reference-run)里，有一次把 “Skydive, stock” 听成了 “Skydive, stop”。如果担心误退出，可以取消勾选 **Skydive, stop!**，改用更容易区分的 **Skydive, stand down.**

**校准发音** 可以保存自己的读法。选择口令，四秒内说一遍，核对面板提示后点 **保存发音**。说错了可点 **结束测试** 放弃。取消勾选 **我的发音** 可以暂时停用个人匹配。要删除特征，选择 **校准发音 → 清除本机发音特征**。

## 隐私与使用范围

- **附近的人或播放的录音也可能唤醒或退出 Skydive。** 校准会辅助通用模型识别发音，无法验证说话人身份。退出口令可能停止正在执行的任务。
- 控制器在内存中处理音频，确认保存后才将发音的数值特征写入本机应用偏好。这些特征属于隐私数据。仓库不含预录人声或个人特征。控制器没有遥测或上传功能。
- 唤醒后，对话交给 Skydive 自己的服务处理。语音保持连接时可能继续消耗额度。退出 Skydive 后，本地监听仍可接收下一次口令。点 **暂停监听** 可停止本地收音。
- 开始语音和退出前会检查是否有未发送的草稿，保留已有草稿。开启操作音时，工具在受控会话中核实鼠标按下事件的来源进程，不记录坐标、按键、屏幕或点击内容。
- 暂停或退出控制器、锁屏、休眠、切换系统用户时，工具会尝试关闭由它开启的语音。服务自身断开也可能中断语音。手动关麦后工具不会自己重开。

## 常见问题

**无法唤醒。** 先从官方桌面应用手动打开一次 Skydive，确认能正常使用。公开版支持标准安装路径 `~/.codex/skydive/Skydive.app` 和位于 `/Applications` 的受支持官方桌面应用。自定义启动参数、多实例和非标准配置目录不在支持范围内。上游改变菜单或控件名称后可能需要适配。

**远程说话没有反应。** 检查「输入」右侧显示的设备和电平。远控会话需要开启麦克风转发，并在 Mac 声音设置里选中转发过来的输入设备。先用「试口令」验证。

**重新编译后无法添加权限。** 先检查同名旧条目和旧副本。只移除确认失效的本工具权限，重新打开新版并按系统提示授权。系统支持限定控制范围时，优先只选 Skydive。

[开发文档](Docs/Development.md) 介绍构建和离线测试。如需反馈问题，请提供操作步骤、系统版本和已脱敏的错误信息。请勿上传录音、发音特征、账号信息、草稿或含私人路径的日志。

## 来源与许可

基于 AdamNaghs 及贡献者的 [Parachute v0.3.0](https://github.com/AdamNaghs/parachute/tree/341a4ebc6b5094e6561bcc6fc7ea8d7ffd2ebc05) 改编，使用 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)、Silero VAD、GigaSpeech 关键词模型和 [NVIDIA Parakeet](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m)。

项目代码按 [Apache 2.0](LICENSE) 开源。模型和依赖适用各自的许可，见 [NOTICE](NOTICE) 与[第三方许可](Resources/Licenses)。本项目由社区独立开发，与 OpenAI 没有隶属关系。
