#ifndef SPS_RANK_PAIR_H
#define SPS_RANK_PAIR_H

#if defined(_MSC_VER)
#define SPS_RESTRICT __restrict
#define SPS_INLINE __inline
#else
#define SPS_RESTRICT restrict
#define SPS_INLINE inline
#endif

/* Reserve bounded stack scratch space. Larger matrices use the single-switch path. */
#define SPS_PAIR_LIMIT 512

static SPS_INLINE void sps_rank_column(real_T *SPS_RESTRICT output,
                                   real_T *SPS_RESTRICT state,
                                   const real_T *SPS_RESTRICT outputGain,
                                   const real_T *SPS_RESTRICT stateGain,
                                   int outputs, int states, int pivot)
{
    const real_T row = output[pivot];
    const real_T newPivot = row * 0.0 + outputGain[pivot] * row;
    int i;
    for (i = 0; i < pivot; ++i)
        output[i] += outputGain[i] * row;
    output[pivot] = newPivot;
    for (i = pivot + 1; i < outputs; ++i)
        output[i] += outputGain[i] * row;
    for (i = 0; i < states; ++i)
        state[i] += stateGain[i] * newPivot;
}

/* Apply two consecutive switches, retaining the arithmetic order within each element. */
static SPS_INLINE void sps_rank_pair_column(real_T *SPS_RESTRICT output,
                                        real_T *SPS_RESTRICT state,
                                        const real_T *SPS_RESTRICT firstOutputGain,
                                        const real_T *SPS_RESTRICT firstStateGain,
                                        const real_T *SPS_RESTRICT secondOutputGain,
                                        const real_T *SPS_RESTRICT secondStateGain,
                                        int outputs, int states, int first, int second)
{
    const real_T firstRow = output[first];
    const real_T firstPivot = firstRow * 0.0 + firstOutputGain[first] * firstRow;
    const real_T secondRow = output[second] + firstOutputGain[second] * firstRow;
    const real_T secondPivot = secondRow * 0.0 + secondOutputGain[second] * secondRow;
    int low = first < second ? first : second;
    int high = first < second ? second : first;
    int i;
    for (i = 0; i < low; ++i) {
        real_T afterFirst = output[i] + firstOutputGain[i] * firstRow;
        output[i] = afterFirst + secondOutputGain[i] * secondRow;
    }
    for (i = low + 1; i < high; ++i) {
        real_T afterFirst = output[i] + firstOutputGain[i] * firstRow;
        output[i] = afterFirst + secondOutputGain[i] * secondRow;
    }
    for (i = high + 1; i < outputs; ++i) {
        real_T afterFirst = output[i] + firstOutputGain[i] * firstRow;
        output[i] = afterFirst + secondOutputGain[i] * secondRow;
    }
    output[first] = firstPivot + secondOutputGain[first] * secondRow;
    output[second] = secondPivot;
    for (i = 0; i < states; ++i) {
        real_T afterFirst = state[i] + firstStateGain[i] * firstPivot;
        state[i] = afterFirst + secondStateGain[i] * secondPivot;
    }
}

/* Derive the next switch's gains from its input column after the first update. */
static SPS_INLINE void sps_next_rank_gains(const real_T *SPS_RESTRICT output,
                                       const real_T *SPS_RESTRICT state,
                                       const real_T *SPS_RESTRICT firstOutputGain,
                                       const real_T *SPS_RESTRICT firstStateGain,
                                       real_T *SPS_RESTRICT nextOutputGain,
                                       real_T *SPS_RESTRICT nextStateGain,
                                       int outputs, int states, int first, int second,
                                       real_T firstPivot, real_T admittance, real_T change)
{
    const real_T row = output[first];
    const real_T diagonal = output[second] + firstOutputGain[second] * row;
    const real_T tmp = diagonal * admittance;
    const real_T pivot = 1.0 / (1 - tmp * change);
    const real_T outputScale = admittance * pivot * change;
    const real_T stateScale = admittance * change;
    int i;
    for (i = 0; i < outputs; ++i)
        nextOutputGain[i] = (output[i] + firstOutputGain[i] * row) * outputScale;
    nextOutputGain[first] = firstPivot * outputScale;
    nextOutputGain[second] = pivot;
    for (i = 0; i < states; ++i)
        nextStateGain[i] = (state[i] + firstStateGain[i] * firstPivot) * stateScale;
}

/* Return one when the next change was applied with the current one. */
static SPS_INLINE int sps_update_rank_columns(real_T *a, real_T *b, real_T *c, real_T *d,
                                          const real_T *outputGain, const real_T *stateGain,
                                          int states, int inputs, int outputs, int pivot,
                                          int remaining, const int_T *indices,
                                          const real_T *admittance, const int_T *change)
{
    int j;
    if (remaining >= 2 && outputs <= SPS_PAIR_LIMIT &&
        states <= SPS_PAIR_LIMIT && pivot != indices[1]) {
        real_T nextOutputGain[SPS_PAIR_LIMIT], nextStateGain[SPS_PAIR_LIMIT];
        const int next = indices[1];
        const real_T *nextColumn = d + next * outputs;
        const real_T firstPivot = nextColumn[pivot] * 0.0 + outputGain[pivot] * nextColumn[pivot];
        sps_next_rank_gains(nextColumn, states ? b + next * states : b, outputGain,
                            stateGain, nextOutputGain, nextStateGain, outputs, states,
                            pivot, next, firstPivot, admittance[next], change[next]);
        for (j = 0; j < states; ++j)
            sps_rank_pair_column(c + j * outputs, a + j * states, outputGain, stateGain,
                                 nextOutputGain, nextStateGain, outputs, states, pivot, next);
        for (j = 0; j < inputs; ++j)
            sps_rank_pair_column(d + j * outputs, states ? b + j * states : b,
                                 outputGain, stateGain, nextOutputGain, nextStateGain,
                                 outputs, states, pivot, next);
        return 1;
    }
    for (j = 0; j < states; ++j)
        sps_rank_column(c + j * outputs, a + j * states,
                        outputGain, stateGain, outputs, states, pivot);
    for (j = 0; j < inputs; ++j)
        sps_rank_column(d + j * outputs, states ? b + j * states : b,
                        outputGain, stateGain, outputs, states, pivot);
    return 0;
}
#endif
