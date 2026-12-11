# simfaster

simfaster 为 `phase_inside_ABC_balanced.slx` 构建加速版 Simulink Rapid Accelerator 目标。它使用本机的 Specialized Power Systems（SPS）求解器，在生成的 C 代码中优化 PLL 延时查找和滑动平均状态更新。

在 Apple Silicon 上，从干净的发布目录重新构建并预热后，完整 4 秒仿真从 MATLAB 函数入口到取得结果用时 **45.24 秒**。所有已记录信号和全局时间向量均与同机原厂 SPS 基准逐位一致。其他复测曾超过 1 分钟，耗时会随运行环境波动。

## 环境与适用范围

- MATLAB、Simulink、该模型所需的工具箱，以及可构建 Rapid Accelerator 目标的本机 C/C++ 工具链。开始之前应能在正常模式运行原始模型。
- SPS 需要在 MATLAB 路径上可用。可在 MATLAB 中运行 `which sfun_spssw_discc_DSS` 检查。本项目只使用本机安装中的 SPS。
- Mac 的实测环境为 Apple Silicon、MATLAB R2026a Update 3 和单独配置的 R2025b SPS 兼容环境。该跨版本配置不属于本项目。
- Windows 构建分支通过 MATLAB 生成的批处理文件调用本机工具链，适合从原生 R2025b 和含 SPS 的 Simscape Electrical 环境开始验证。Windows 尚未实机测试。 [MathWorks R2025b 编译器列表](https://www.mathworks.com/content/dam/mathworks/mathworks-dot-com/support/sysreq/files/system-requirements-release-2025b-supported-compilers.pdf#page=3)
- 优化针对一个特定的模型版本。请自行提供原始模型，并检查文件名和 SHA-256。

| 文件名 | SHA-256 |
| --- | --- |
| `phase_inside_ABC_balanced.slx` | `0b050e266891980fdca2a064c62e3e7245c9e1a4e6a42c8147dc3bedd6a5dd26` |

## 在 MATLAB 中运行

将本目录设为 MATLAB 当前文件夹或加入 MATLAB 路径。把 `modelFile` 换成原始 SLX 的绝对路径。

```matlab
modelFile = "C:/work/phase_inside_ABC_balanced.slx";
[out, elapsed] = run_sps_fast(modelFile);
```

默认仿真 4 秒。`out` 为 `Simulink.SimulationOutput`，`elapsed` 为 `sim` 调用的墙钟时间，包含该次仿真的初始化、执行和结束阶段。首次使用需要在 `build/` 下编译目标。后续复用目标时，命令行另显示从函数入口到取得结果的时间。

```matlab
% 提前构建目标
run_sps_fast(modelFile, Action="prepare")

% 在 Simulink 中打开已配置好的原始模型，再点 Run
run_sps_fast(modelFile, Action="open")
```

`Action="open"` 为当前 Simulink 会话配置 Rapid Accelerator 和项目缓存。它使用已验证文件身份的缓存目标，并关闭 Simulink 的目标自动重建检查。编辑模型时，请关闭此窗口，用普通模式重新打开模型。此加速入口会拒绝哈希不同的 SLX。 [MathWorks 关于目标重建的说明](https://www.mathworks.com/help/simulink/ug/code-regeneration-in-accelerated-models.html)

## 优化方式

- 对单调的 PLL 环形历史缓冲区，用二分查找缩短插值区间搜索。缓冲区不满足条件时走原搜索路径。区间确定后继续使用生成代码中的插值公式。
- 四个滑动平均块直接更新已有的累加状态数组，省去每步复制 9,999 个双精度元素再写回的操作，保持原有浮点累加顺序。
- 保留模型的 1 µs SPS 采样周期，调用原厂 SPS MEX。优化应用于针对原始模型在本机生成的 C 代码。若生成结构和预期不符，补丁阶段会报错。

## 复现精度对照

在同一台机器、同一套 MATLAB 和 SPS 运行环境中分别运行原模型和加速版。以下命令应在干净的 MATLAB 会话执行，`modelFile` 沿用前面的绝对路径。

```matlab
[~, model] = fileparts(modelFile);
load_system(modelFile);

baseline = Simulink.SimulationInput(model);
baseline = baseline.setModelParameter("SimulationMode", "normal", "StopTime", "4");
out = sim(baseline);
save("reference.mat", "out", "-v7.3");
close_system(model, 0);

out = run_sps_fast(modelFile);
save("optimized.mat", "out", "-v7.3");

compare_runs("reference.mat", "optimized.mat")
```

`compare_runs` 对比已保存的数值序列、其时间轴和信号日志。对开头 4 秒的原厂 SPS 基准，实测导出波形 `Ea1_real`、`Ea2_real`、`Ua1`、`Ua2`、`peakToPeak` 各为 4,000,001 个样本，`tout` 为 4,018,935 个时间点，逐位差异为零。此对照范围是已记录输出。

## 耗时记录

| 运行方式 | 完整 4 秒墙钟时间 | 边界 |
| --- | ---: | --- |
| 原厂 SPS，普通模式 | 17 分 51 秒 | 含本次仿真的初始化和结束 |
| 发布版，干净构建后验证 | 45.24 秒 | 已加载并预热，从 MATLAB 函数入口到结果 |
| 优化版，早期运行 | 55.17 秒 | 已构建并预热后的 `sim` |
| 优化版，MATLAB 入口复测 | 64.96 秒 | 已加载模型，从函数入口到结果 |
| 优化版，macOS 应用启动后复测 | 79.81 秒 | 已加载模型，从函数入口到结果 |

发布版的首次目标构建实测用时 123.95 秒。构建、25 ms 预热仿真和向磁盘保存结果均在 45.24 秒之外。不同机器上的速度和逐位一致性请用同机原厂基准重新验证。

## 源代码与发布

| 文件 | 用途 |
| --- | --- |
| `run_sps_fast.m` | MATLAB 入口、平台构建和缓存验证 |
| `prepare_rapid_kernels.m` | 匹配并修改本机生成的模型 C 源码 |
| `rapid_delay_kernel.h` | 环形缓冲区的查找辅助函数 |
| `compare_runs.m` | 逐位对照仿真结果 |

发布目录只包含项目源代码和文档。模型、MATLAB 和 SPS 文件、生成 C 文件、二进制及仿真数据由使用者在本机提供或生成。

项目许可证待维护者确定。
