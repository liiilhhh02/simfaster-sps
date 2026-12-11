function prepare_rapid_kernels(sourceFile)
% Patch the generated target for the validated phase_inside_ABC_balanced model.
sourceFile = char(sourceFile);
source = fileread(sourceFile);
source = patch_delay(source);
source = patch_average(source);
header = fullfile(fileparts(mfilename('fullpath')), 'rapid_delay_kernel.h');
[ok, message] = copyfile(header, fileparts(sourceFile));
assert(ok, '%s', message);
fid = fopen(sourceFile, 'w');
assert(fid >= 0, 'Cannot write %s.', sourceFile);
cleanup = onCleanup(@() fclose(fid));
assert(fwrite(fid, source, 'char') == numel(source), 'Incomplete write to %s.', sourceFile);
end

function source = patch_delay(source)
% Read the generated field names from the three call sites.
member = '(rtDW\s*\.\s*\w+\s*\[\s*\d+\s*\])';
call = ['rt_VTDelayfindtDInterpolate\s*\(\s*rtX\s*\.\s*(\w+)\s*\[\s*([012])\s*\]' ...
    '\s*,\s*\(\s*real_T\s*\*\s*\)\s*' member ...
    '\s*,\s*' member '\s*,\s*' member '\s*,\s*' member '\s*,\s*&\s*' member];
calls = regexp(source, call, 'tokens');
assert(numel(calls) == 3 && isequal(sort(cellfun(@(c) str2double(c{2}), calls)), 0:2), ...
    'Generated PLL no longer matches the three validated delay buffers.');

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
state = 'localDW\s*->\s*\w+\s*\.\s*pCumSumRev';
zeros = '\s*\[\s*0\s*\]';
count = '\s*,\s*9999U\s*\*\s*sizeof\s*\(\s*real_T\s*\)\s*\)\s*;';
forward = ['memcpy\s*\(\s*&\s*(' buffer ')' zeros '\s*,\s*&\s*(' state ')' zeros count];
match = regexp(source, forward, 'tokens');
assert(isscalar(match), 'Unexpected generated moving-average copy.');
persistentArray = match{1}{2};
reverse = ['memcpy\s*\(\s*&\s*' state zeros '\s*,\s*&\s*' buffer zeros count];
source = replace_once(source, forward, '');
source = replace_once(source, reverse, '');
assert(numel(regexp(source, buffer, 'start')) == 3, 'Unexpected moving-average scratch references.');
source = regexprep(source, buffer, persistentArray);
end

function source = replace_once(source, pattern, replacement)
assert(isscalar(regexp(source, pattern, 'start')), ...
    'Generated code did not match the expected pattern: %s', pattern);
source = regexprep(source, pattern, replacement);
end
