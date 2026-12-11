function kernels = prepare_rapid_kernels(sourceFile)
% Patch each recognized kernel independently in a locally generated target.
sourceFile = char(sourceFile);
source = fileread(sourceFile);
[source, delay] = try_patch(source, @patch_delay);
[source, average] = try_patch(source, @patch_average);
kernels = strings(1,0);
if delay
    header = fullfile(fileparts(mfilename('fullpath')), 'rapid_delay_kernel.h');
    [ok, message] = copyfile(header, fileparts(sourceFile));
    assert(ok, '%s', message);
    kernels(end+1) = "PLL delay lookup";
end
if average
    kernels(end+1) = "in-place moving average";
end
if isempty(kernels), return; end
fid = fopen(sourceFile, 'w');
assert(fid >= 0, 'Cannot write %s.', sourceFile);
cleanup = onCleanup(@() fclose(fid));
assert(fwrite(fid, source, 'char') == numel(source), 'Incomplete write to %s.', sourceFile);
end

function [source, applied] = try_patch(source, patch)
applied = false;
try
    source = patch(source);
    applied = true;
catch errorInfo
    if ~strcmp(errorInfo.identifier, 'simfaster:UnsupportedGeneratedCode')
        rethrow(errorInfo);
    end
    fprintf('Skipped %s: %s\n', func2str(patch), errorInfo.message);
end
end

function source = patch_delay(source)
% Read the generated field names from the three call sites.
member = '(rtDW\s*\.\s*\w+\s*\[\s*\d+\s*\])';
call = ['rt_VTDelayfindtDInterpolate\s*\(\s*rtX\s*\.\s*(\w+)\s*\[\s*([012])\s*\]' ...
    '\s*,\s*\(\s*real_T\s*\*\s*\)\s*' member ...
    '\s*,\s*' member '\s*,\s*' member '\s*,\s*' member '\s*,\s*&\s*' member];
calls = regexp(source, call, 'tokens');
require_layout(numel(calls) == 3 && isequal(sort(cellfun(@(c) str2double(c{2}), calls)), 0:2), ...
    'Generated PLL layout does not match the supported three-delay pattern.');

source = replace_once(source, '(real_T\s+rt_VTDelayfindtDInterpolate\s*\()', ...
    [sprintf('\n#include "rapid_delay_kernel.h"\n') '$1']);
local = sprintf('\nint_T sps_phase = -1;\n');
for callIndex = 1:numel(calls)
    phase = str2double(calls{callIndex}{2});
    buffer = calls{callIndex}{3};
    size = calls{callIndex}{4};
    head = calls{callIndex}{5};
    tail = calls{callIndex}{6};
    last = calls{callIndex}{7};
    local = [local sprintf('if (pLast == &%s) sps_phase = %d;\n', last, phase)];
    state = sprintf('rtX\\s*\\.\\s*%s\\s*\\[\\s*%d\\s*\\]', calls{callIndex}{1}, phase);
    reset = [state '\s*=\s*0\.0\s*;'];
    source = replace_once(source, ['(' reset ')'], ...
        ['$1' sprintf('\nsps_delay_sorted[%d] = true;\n', phase)]);
    append = ['\]\s*=\s*' state '\s*;'];
    check = sprintf(['\nsps_check_delay_append(%d, (const real_T *)%s + 2 * %s, ' ...
        '%s, %s, %s, rtX.%s[%d]);\n'], phase, buffer, size, size, head, tail, calls{callIndex}{1}, phase);
    source = replace_once(source, ['(' append ')'], ['$1' check]);
end
local = [local sprintf('const boolean_T sps_has_history = !(minorStepAndTAtLastMajorOutput && head == tail);\n')];
source = replace_once(source, '(real_T\s*\*\s*xBuf\s*=\s*uBuf\s*\+\s*2\s*\*\s*bufSz\s*;)', ['$1' local]);
source = replace_once(source, '(k\s*=\s*\*\s*pLast\s*;)(?=\s*n\s*=\s*0\s*;)', ...
    ['$1' sprintf(['\nif (sps_phase >= 0 && sps_has_history && sps_delay_sorted[sps_phase] && isfinite(x)) {\n' ...
    '    k = sps_delay_hint(x, xBuf, bufSz, head, tail, k);\n}\n'])]);
end

function source = patch_average(source)
buffer = 'localB\s*->\s*csumrev';
state = 'localDW\s*->\s*(\w+)\s*\.\s*pCumSumRev';
zeros = '\s*\[\s*0\s*\]';
count = ['\s*,\s*%s\s*[uU]?\s*\*\s*sizeof\s*\(\s*real_T\s*\)\s*\)\s*;'];
% Use a literal replacement for %s so the regular expression keeps its escapes.
forward = ['memcpy\s*\(\s*&\s*' buffer zeros '\s*,\s*&\s*' state zeros strrep(count, '%s', '(\d+)')];
[copyStart, copyEnd, match] = regexp(source, forward, 'start', 'end', 'tokens');
require_layout(isscalar(match), 'Unexpected generated moving-average copy.');
field = match{1}{1};
arraySize = match{1}{2};
reverse = ['memcpy\s*\(\s*&\s*' strrep(state, '(\w+)', field) zeros ...
    '\s*,\s*&\s*' buffer zeros strrep(count, '%s', arraySize)];
[backStart, backEnd] = regexp(source, reverse, 'start', 'end');
require_layout(isscalar(backStart) && backStart > copyEnd, 'Unexpected generated moving-average copy-back.');
body = source(copyEnd+1:backStart-1);
require_layout(numel(regexp(body, buffer, 'start')) == 3 && ...
    numel(regexp(source, buffer, 'start')) == 5, 'Unexpected moving-average scratch references.');
body = regexprep(body, buffer, ['localDW->' field '.pCumSumRev']);
source = [source(1:copyStart-1) body source(backEnd+1:end)];
end

function source = replace_once(source, pattern, replacement)
require_layout(isscalar(regexp(source, pattern, 'start')), ...
    'Generated code did not match the expected pattern: %s', pattern);
source = regexprep(source, pattern, replacement);
end

function require_layout(condition, message, varargin)
if ~condition
    error('simfaster:UnsupportedGeneratedCode', message, varargin{:});
end
end
