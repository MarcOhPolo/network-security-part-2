# Model results log

This log records how the non-noisy closed-world benchmark changes as datasets
are added. Results are accuracy on a stratified 40% visit-level test split
(`random_state=42`). k-NN, SVM, and Random Forest use five-fold CV for model
selection on the training split; the CNN uses a fixed configuration.

## Results so far

| Dataset | Visits | Sites | k-NN | SVM | Random Forest | CNN |
|---|---:|---:|---:|---:|---:|---:|
| Day4 | 1,915 | 15 | 0.845 | 0.928 | 0.953 | 0.714 |
| Day5 new links | 1,910 | 15 | 0.626 | 0.810 | 0.914 | 0.703 |
| Combined days 1, 2, 4, 5 | 4,127 | 30 | 0.678 | 0.789 | 0.900 | 0.742 |

The original day4 k-NN baseline with fixed `k=5` scored 0.830. The later
day4 comparison tuned k-NN on the training split and scored 0.845.

## What changed

- Day1: 152 visits across 3 sites.
- Day2: 150 visits across the same 3 sites.
- Day4: 1,915 visits across 15 sites, including those 3 sites.
- Day5: 1,910 visits across 15 new sites.
- Combining the collections gives 4,127 visits and 30 distinct site labels.
  Visit IDs are prefixed by collection so IDs that restart on different days
  remain separate.

Adding sites alone need not cause a notable accuracy drop if the new sites
are well separated. Here, site mix and capture collections also changed, so
the results do not isolate the effect of class count.

## Evaluation notes

- Split visits after packet aggregation so packets from one visit cannot land
  in both train and test.
- Scores measure known-site classification on a random split of pooled
  collections. They do not measure performance on unseen sites or a fully
  held-out capture day.
- Day4 and day5 both have 15 sites, but k-NN test accuracy differs (0.845 vs.
  0.626; CV accuracy 0.842 vs. 0.570). Day5 errors cluster among sites such
  as Arch Linux/Wiktionary and ObscureGamers/Kanjisho, suggesting overlapping
  summary features for k-NN; Random Forest reaches 0.914, so this appears
  model-specific rather than a lack of signal in the data.
- The CNN uses the first 1,024 packets per visit, represented by direction and
  log-scaled payload. Its results can vary with initialization and training.
- When adding data, record the collection, visits, site count, split, model
  settings, and test accuracy here. Keep the protocol fixed where possible.

## noise comparison

The matched noisy set has 3,802 visits across the same 30 sites. The archive's
unmatched `gnu_org` site was excluded. Results use a stratified 40% visit-level
test split (`random_state=42`); clean-trained models use the existing combined
clean benchmark.

| Model | Clean test | Clean-trained, noisy test | Noisy-trained, noisy test |
|---|---:|---:|---:|
| k-NN | 0.678 | 0.037 | 0.249 |
| SVM | 0.789 | 0.044 | 0.295 |
| Random Forest | 0.900 | 0.034 | 0.277 |
| CNN | 0.742 | 0.039 | 0.224 |

Clean-trained performance on noisy visits is near the 1/30 chance level,
showing a substantial distribution shift. Training on noisy visits improves
results, but accuracy remains much lower than on clean test visits.
