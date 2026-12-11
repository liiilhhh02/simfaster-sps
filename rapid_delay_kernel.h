#ifndef SPS_RAPID_DELAY_KERNEL_H
#define SPS_RAPID_DELAY_KERNEL_H

#include <math.h>

static boolean_T sps_delay_sorted[3];

static void sps_check_delay_append(int_T phase, const real_T *values,
                                   int_T size, int_T head, int_T tail, real_T x)
{
    if (head == tail) {
        sps_delay_sorted[phase] = isfinite(x);
        return;
    }
    const int_T prev = head == 0 ? size - 1 : head - 1;
    sps_delay_sorted[phase] =
        sps_delay_sorted[phase] && isfinite(x) && values[prev] <= x;
}

static int_T sps_delay_offset(int_T index, int_T tail, int_T size)
{
    return index >= tail ? index - tail : size - tail + index;
}

static int_T sps_delay_index(int_T offset, int_T tail, int_T size)
{
    return offset < size - tail ? tail + offset : offset - (size - tail);
}

static int_T sps_delay_hint(real_T x, const real_T *values, int_T size,
                          int_T head, int_T tail, int_T hint)
{
    const int_T last = sps_delay_offset(head, tail, size);
    if (hint < 0 || hint >= size || sps_delay_offset(hint, tail, size) > last) {
        return hint;
    }
    const int_T next = hint == size - 1 ? 0 : hint + 1;
    const int_T prev = hint == 0 ? size - 1 : hint - 1;
    if (x - values[hint] > 1.0) {
        if (hint == head || x - values[next] <= 1.0) {
            return hint;
        }
    } else {
        if (hint == tail) {
            return hint;
        }
        if (x - values[prev] > 1.0) {
            return prev;
        }
    }

    int_T lo = 0, hi = last + 1;
    while (lo < hi) {
        const int_T mid = lo + (hi - lo) / 2;
        const int_T index = sps_delay_index(mid, tail, size);
        if (x - values[index] > 1.0) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return sps_delay_index(lo == 0 ? 0 : lo - 1, tail, size);
}

#endif
