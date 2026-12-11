function [solverFolder, elapsed] = build_sps_dss_pair(sourceFile)
% Build a local SPS MEX with column-wise updates for pairs of switch changes.
arguments
    sourceFile (1,1) string = ""
end
sourceName = "sfun_spssw_discc_DSS.c";
if sourceFile == ""
    solver = which('sfun_spssw_discc_DSS');
    assert(~isempty(solver), 'The installed SPS solver must be on the MATLAB path.');
    sourceFile = fullfile(fileparts(solver), sourceName);
end
assert(isfile(sourceFile), 'Cannot find installed SPS source %s.', sourceFile);
sourceFile = string(java.io.File(char(sourceFile)).getCanonicalPath());
vendorFolder = fileparts(sourceFile);
project = fileparts(mfilename('fullpath'));
buildClock = tic;

code = fileread(sourceFile);
start = strfind(code, '/* Copy row nSw of Cs into tmp1 and zero it out in Cs */');
finish = strfind(code, '} /* end for k */');
assert(isscalar(start) && isscalar(finish) && start < finish, ...
    'This SPS release does not have the supported DSS rank-update layout.');
% Verify the gain and arithmetic expressions the paired update depends on.
layoutStart = strfind(code, 'DEBUT de mise a jour a jour des matrices ABCD_Global');
assert(isscalar(layoutStart) && layoutStart < start, 'Unrecognized DSS rank-update layout.');
section = regexprep(code(layoutStart:finish), '/\*[\s\S]*?\*/', '');
section = regexprep(section, '\s+', '');
expected = [
    "nSw=idxSwChng[k];"
    "tmp=Ds[nSwXnOutputs+nSw]*yswitch[nSw];"
    "temp=1.0/(1-tmp*kSw);"
    "temp2=yswitch[nSw]*temp*kSw;"
    "DxCol[nSw]=temp;"
    "temp2=yswitch[nSw]*kSw;"
    "BDcol[i]=Bs[i+nSwXnStates]*temp2;"
    "tmp1[i]=Cs[nSw+i*nOutputs];"
    "tmp2[i]=Ds[nSw+i*nOutputs];"
    "kMult=(idx2==nSwXnStates?0.0:1.0);"
    "Cs[j*nOutputs+i]=Cs[j*nOutputs+i]*kMult+tmp;"
    "kMult=(idx2==nSwXnInputs?0.0:1.0);"
    "Ds[j*nOutputs+i]=Ds[j*nOutputs+i]*kMult+tmp;"
    "tmp=BDcol[i]*Cs[j*nOutputs+nSw];"
    "As[j*nStates+i]=As[j*nStates+i]+tmp;"
    "tmp=BDcol[i]*Ds[j*nOutputs+nSw];"
    "Bs[j*nStates+i]=Bs[j*nStates+i]+tmp;"
];
assert(all(cellfun(@(value) contains(section, value), cellstr(expected))), ...
    'This SPS release does not have the supported DSS rank-update expressions.');

% The original switch gain calculation stays in the generated copy.
body = ['k += sps_update_rank_columns(As, Bs, Cs, Ds, DxCol, BDcol, ' ...
    'nStates, nInputs, nOutputs, nSw, nbSwChng - k, idxSwChng + k, ' ...
    'yswitch, SwitchChange);' newline '            '];
code = [code(1:start-1), body, code(finish:end)];
include = '#include "simstruc.h"';
assert(isscalar(strfind(code, include)), 'Cannot identify the Simulink C header.');
code = strrep(code, include, [include newline '#include "sps_rank_pair.h"']);

root = fullfile(project, 'build', 'dss-pair');
if ~isfolder(root), mkdir(root); end
solverFolder = string(tempname(root));
mkdir(solverFolder);
% Simulink also resolves the S-function's source modules beside the MEX.
dependencies = [fullfile(vendorFolder, ["DSS_Utils.c", "DSS_Utils.h"]), ...
    fullfile(project, "sps_rank_pair.h")];
for file = dependencies
    [ok, message] = copyfile(file, solverFolder);
    assert(ok, '%s', message);
end
temporarySource = fullfile(solverFolder, sourceName);
fid = fopen(temporarySource, 'w');
assert(fid >= 0, 'Cannot write %s.', temporarySource);
closeSource = onCleanup(@() fclose(fid));
assert(fwrite(fid, code, 'char') == numel(code), 'Incomplete write to %s.', temporarySource);
clear closeSource

compiler = mex.getCompilerConfigurations('C', 'Selected');
assert(~isempty(compiler), 'Select a supported C compiler with mex -setup C.');
if ispc && contains(compiler.Name, 'Microsoft')
    flags = 'COMPFLAGS=$COMPFLAGS /O2 /fp:strict';
else
    flags = 'CFLAGS=$CFLAGS -O3 -ffp-contract=off -fno-fast-math';
end
mex('-R2017b', '-O', flags, '-outdir', char(solverFolder), char(temporarySource));
assert(isfile(fullfile(solverFolder, "sfun_spssw_discc_DSS." + mexext)), ...
    'DSS MEX was not created.');
elapsed = toc(buildClock);
end
