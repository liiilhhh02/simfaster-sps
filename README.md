# simfaster

simfaster 为 Simulink SPS 模型构建 Rapid Accelerator 目标，优化生成代码中的 PLL 延时查找和滑动平均，并支持用同一个编译目标扫可调参数。项目还提供可选的 SPS DSS 开关矩阵优化。下面的性能和精度数据来自 `phase_inside_ABC_balanced.slx`。

在 Apple Silicon 上，从干净的发布目录重新构建并预热后，完整 4 秒仿真从 MATLAB 函数入口到取得结果用时 **45.24 秒**。所有已记录信号和全局时间向量均与同机原厂 SPS 基准逐位一致。其他复测曾超过 1 分钟，耗时会随运行环境波动。

## 环境与适用范围

- MATLAB、Simulink、该模型所需的工具箱，以及可构建 Rapid Accelerator 目标的本机 C/C++ 工具链。开始之前应能在正常模式运行原始模型。
- SPS 需要在 MATLAB 路径上可用。可在 MATLAB 中运行 `which sfun_spssw_discc_DSS` 检查。本项目只使用本机安装中的 SPS。
- Mac 的实测环境为 Apple Silicon、MATLAB R2026a Update 3 和单独配置的 R2025b SPS 兼容环境。该跨版本配置不属于本项目。
- Windows 构建分支通过 MATLAB 生成的批处理文件调用本机工具链，适合从原生 R2025b 和含 SPS 的 Simscape Electrical 环境开始验证。Windows 尚未实机测试。 [MathWorks R2025b 编译器列表](https://www.mathworks.com/content/dam/mathworks/mathworks-dot-com/support/sysreq/files/system-requirements-release-2025b-supported-compilers.pdf#page=3)
- 请自行提供模型文件。入口接受另存、改名和修改后的模型。可应用的优化由本机生成的代码结构决定。

## 在 MATLAB 中运行

将本目录设为 MATLAB 当前文件夹或加入 MATLAB 路径。把 `modelFile` 换成你的模型路径。

```matlab
modelFile = "C:/work/phase_inside_ABC_balanced.slx";
[out, elapsed] = run_sps_fast(modelFile);
```

默认仿真 4 秒。`out` 为 `Simulink.SimulationOutput`，`elapsed` 为 `sim` 调用的墙钟时间，包含该次仿真的初始化、执行和结束阶段。首次使用需要在 `build/` 下编译目标。再次调用时按文件路径、时间戳和大小决定是否复用缓存。保存修改后的模型再调用入口，会自动构建新目标。后续复用目标时，命令行另显示从函数入口到取得结果的时间。

```matlab
% 提前构建目标
run_sps_fast(modelFile, Action="prepare")

% 在 Simulink 中打开已配置好的模型，再点 Run
run_sps_fast(modelFile, Action="open")

% 模型依赖的外部脚本、工作区参数或数据改变时，主动重建
run_sps_fast(modelFile, Rebuild=true)
```

`Action="open"` 为当前 Simulink 会话配置 Rapid Accelerator 和项目缓存。窗口里的 Run 按钮使用准备时的目标。编辑并保存模型后，再调用一次入口更新目标，然后点 Run。若通过另一个进程覆盖了已打开的模型文件，请关闭并重新打开该文件。 [MathWorks 关于目标重建的说明](https://www.mathworks.com/help/simulink/ug/code-regeneration-in-accelerated-models.html)

## 在 MATLAB 中扫阶跃电阻

对 CHB 基准模型，运行一次 `prepare_sps_steps`，生成一个可扫参的 SLX 副本。副本用模型工作区变量 `LoadStepA1` 和 `LoadStepA2` 保存 `Step1` 和 `Step2` 的阶跃后电阻，默认值沿用原模型。用 Windows 时，把下面路径换成已存在的目录。

```matlab
sweepFile = "C:/work/phase_inside_sweep.slx";
defaults = prepare_sps_steps(modelFile, sweepFile);

cases = [defaults, defaults];
cases(2).LoadStepA1 = 19.4;
cases(2).LoadStepA2 = 21.8;
[out, elapsed, timing] = run_sps_fast(sweepFile, 4, ParameterSets=cases);

out(2).Ua1
timing.BuildSeconds
timing.ParameterSeconds
```

同一副本只需构建一个目标。之后传入新的一组 `cases` 即可继续复用，MATLAB 会按输入顺序返回结果。每个输出保留模型已配置的全部日志。运行大量工况时可以分批调用，控制 MATLAB 内存占用。对使用 SLX 内置模型工作区的其他模型，第三个参数可传入变量名到 Step 相对路径的映射，例如 `struct('TrialResistance', "Branch/Step")`。

已有可调变量的模型可直接传 `ParameterSets`，每个字段使用目标中唯一注册的可调变量名，参数值符合构建时的数据类型和维度。阶跃时间、拓扑或其他构建期设置改变时，保存模型并重新构建。使用 `Action="prepare"` 可以单独计时并提前完成构建，`timing` 会报告原厂构建、优化内核重编、各工况参数准备及函数总墙钟时间。 [MathWorks 关于 Rapid Accelerator 参数调节的说明](https://www.mathworks.com/help/simulink/ug/code-regeneration-in-accelerated-models.html)

## 启用 DSS 开关矩阵优化

在干净的 MATLAB 会话中先配置 SPS 路径，然后编译并选择可选的 DSS MEX，再构建模型目标。需要本机 SPS 安装包含兼容的 `sfun_spssw_discc_DSS.c` 及其依赖，并且已通过 `mex -setup C` 选择编译器。

```matlab
solverFolder = build_sps_dss_pair();
addpath(solverFolder, "-begin")

% 在 MATLAB 扫参，或用 Action="open" 打开模型后点击 Run
[out, elapsed] = run_sps_fast(sweepFile, 4, ParameterSets=cases);
```

后续会话可以直接将同一个 `solverFolder` 加入路径。C 内核在列主序矩阵上相邻处理两次开关状态变化，以减少对同一列的重复读写。每个元素按原顺序执行两次乘法和加法，编译时禁用浮点乘加融合。Windows 编译分支使用本机 MEX 工具链，实机测试环境为 Apple Silicon。 [MathWorks MEX 构建文档](https://www.mathworks.com/help/matlab/ref/mex.html)

## 优化方式

- 对单调的 PLL 环形历史缓冲区，用二分查找缩短插值区间搜索。缓冲区不满足条件时走原搜索路径。区间确定后继续使用生成代码中的插值公式。
- 滑动平均直接更新已有的累加状态数组，保持原有浮点累加顺序。基准模型有四个相关块，每块每步省去两个含 9,999 个双精度元素的数组复制。
- 优化保留模型的采样周期。PLL 和滑动平均独立匹配，逐项报告是否启用。两个模式都未匹配时，运行标准 Rapid Accelerator。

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

要对照非默认工况，可在原厂运行前用 `set_param` 设置原模型的 `Step1`、`Step2` 的 `After`，随后用相同数值构造 `ParameterSets` 运行加速版。验证可选 DSS 时，在保存原厂基准以后再将本地编译的 MEX 目录放到 MATLAB 路径首位。

## 耗时记录

| 运行方式 | 完整 4 秒墙钟时间 | 边界 |
| --- | ---: | --- |
| 原厂 SPS，普通模式 | 17 分 51 秒 | 含本次仿真的初始化和结束 |
| 发布版，干净构建后验证 | 45.24 秒 | 已加载并预热，从 MATLAB 函数入口到结果 |
| 优化版，早期运行 | 55.17 秒 | 已构建并预热后的 `sim` |
| 优化版，MATLAB 入口复测 | 64.96 秒 | 已加载模型，从函数入口到结果 |
| 优化版，macOS 应用启动后复测 | 79.81 秒 | 已加载模型，从函数入口到结果 |

早期发布版的首次目标构建实测用时 123.95 秒。构建、25 ms 预热仿真和向磁盘保存结果均在 45.24 秒之外。

### 构建与扫参复测

| 实测阶段 | 重编所有对象 | 复用配套对象 |
| --- | ---: | ---: |
| Simulink 生成并首次编译目标 | 121.29 秒 | 138.59 秒 |
| 优化内核补丁、重编及链接 | 9.11 秒，23 个编译单元 | 1.30 秒，1 个编译单元 |
| 目标构建总计 | 130.46 秒 | 139.92 秒 |

两次冷构建的 Simulink 阶段有波动。复用配套对象省去了 22 个编译单元，把内核重编阶段缩短了 7.81 秒。同一个新目标随后跑完两组 4 秒工况，默认工况用时 51.71 秒，改变两路阶跃后电阻的工况用时 50.51 秒，两次参数准备分别用时 13.8 和 22.1 毫秒，构建用时均为零。两组波形在 2.5 秒阶跃前一致，阶跃后随设置变化。

### DSS 实测

同一 MATLAB 进程复用已构建的 Rapid Accelerator 目标。每次先预热 25 ms，按原厂 DSS 和成对更新 DSS 的次序交替，各跑两次完整 4 秒仿真。

| DSS 实现 | 第一次 | 第二次 | 平均 |
| --- | ---: | ---: | ---: |
| 原厂 MEX | 49.59 秒 | 49.81 秒 | 49.70 秒 |
| 成对更新 MEX | 40.27 秒 | 38.50 秒 | 39.39 秒 |

换用成对更新后，完整仿真墙钟时间平均少了 20.8%。两次优化仿真的五路已记录波形及时间向量均与原厂 Normal 基准逐位一致。本地 MEX 构建实测约 2 秒。

从本项目 MATLAB 入口启用成对更新后，干净构建目标耗时 140.59 秒。预热后的默认和非默认工况分别用时 37.02 和 37.21 秒。两组共用同一个目标，从函数入口到返回两组结果共用时 74.38 秒。

非默认工况的原厂 Normal 仿真用时 1,077.42 秒。两种工况各自对照原厂 Normal 时，五路已记录波形、各自的时间轴和全局 `tout` 均逐位一致。非默认工况的 `tout` 有 4,018,694 个时间点。

## 源代码与发布

| 文件 | 用途 |
| --- | --- |
| `run_sps_fast.m` | MATLAB 入口、平台构建和缓存验证 |
| `prepare_sps_steps.m` | 生成 Step 终值可调的模型副本 |
| `build_sps_dss_pair.m`、`sps_rank_pair.h` | 用本机 SPS 源码构建 DSS 开关矩阵优化 |
| `prepare_rapid_kernels.m` | 匹配并修改本机生成的模型 C 源码 |
| `rapid_delay_kernel.h` | 环形缓冲区的查找辅助函数 |
| `compare_runs.m` | 逐位对照仿真结果 |

发布目录只包含项目源代码和文档。模型、MATLAB 和 SPS 文件、生成 C 文件、二进制及仿真数据由使用者在本机提供或生成。

项目许可证待维护者确定。
