<?php

namespace PANDORA\Models;

/**
 * Deterministic cohort-regime advisor recommending curated, installed modeling
 * algorithm presets and emitting per-package and cohort-level suitability warnings.
 */
class RegimeAdvisorService {
	/** @var array<string, array{label: string, description: string, classification: string[], regression: string[], survival: string[]}> */
	private const PRESETS = [
		'high_dim_omics' => [
			'label' => 'High-Dimensional Omics (P >> N)',
			'description' => 'Regularized linear, shrinkage discriminant, latent-variable, and random-forest learners suited to wide feature matrices.',
			'classification' => ['glmnet', 'sda', 'sparseLDA', 'spls', 'svmLinear', 'widekernelpls', 'ranger'],
			'regression' => ['glmnet', 'spls', 'pls', 'ridge', 'svmLinear', 'ranger'],
			'survival' => ['coxnet_lasso', 'coxnet_elastic', 'coxnet_ridge'],
		],
		'small_n' => [
			'label' => 'Small-N Regularized Screening',
			'description' => 'Low-variance linear, Bayesian, and shrinkage estimators that limit overfitting when training units or minority counts are small.',
			'classification' => ['glmnet', 'bayesglm', 'lda', 'naive_bayes', 'svmLinear', 'pls'],
			'regression' => ['glmnet', 'ridge', 'rlm', 'pls', 'bayesglm'],
			'survival' => ['coxnet_ridge', 'coxnet_lasso', 'coxph'],
		],
		'clinical_tabular' => [
			'label' => 'Clinical Tabular',
			'description' => 'Balanced mix of interpretable parametric baselines and strong tree/kernel learners for moderate-dimensional structured cohorts.',
			'classification' => ['glmnet', 'glm', 'bayesglm', 'lda', 'ranger', 'xgbTree', 'svmRadial'],
			'regression' => ['lm', 'rlm', 'glmnet', 'ranger', 'xgbTree', 'cubist'],
			'survival' => ['coxph', 'coxnet_elastic', 'coxnet_lasso', 'coxnet_ridge'],
		],
		'nonlinear_interaction' => [
			'label' => 'Non-Linear Interaction Suite',
			'description' => 'Tree ensembles, gradient boosting, kernel machines, and averaged neural nets for capturing complex feature interactions.',
			'classification' => ['ranger', 'rf', 'xgbTree', 'gbm', 'svmRadial', 'avNNet'],
			'regression' => ['ranger', 'rf', 'xgbTree', 'gbm', 'svmRadial', 'cubist'],
			'survival' => [],
		],
		'imbalanced' => [
			'label' => 'Imbalanced Cohort Suite',
			'description' => 'Class-weighted SVMs, regularized regressions, and ensemble trees paired with recommended class resampling.',
			'classification' => ['glmnet', 'ranger', 'xgbTree', 'svmLinearWeights2', 'svmRadialWeights', 'bayesglm'],
			'regression' => [],
			'survival' => [],
		],
		'fast_sanity' => [
			'label' => 'Fast Sanity Run',
			'description' => 'Quick, reliable baseline learners for smoke-testing pipeline configuration, splits, and preprocessing end to end.',
			'classification' => ['glmnet', 'bayesglm', 'lda'],
			'regression' => ['lm', 'glmnet', 'ridge'],
			'survival' => ['coxph', 'coxnet_lasso'],
		],
	];

	/** @var string[] */
	private const SMALL_N_COLLAPSE_IDS = [
		'rpart', 'rpart1SE', 'rpart2', 'rpartCost', 'rpartScore',
		'C5.0Tree', 'C5.0Rules', 'evtree', 'partDSA',
	];

	/** @var string[] */
	private const P_GE_N_UNREGULARIZED_IDS = [
		'glm', 'lm', 'lda', 'lda2', 'qda', 'QdaCov', 'multinom', 'polr',
		'glmStepAIC', 'lmStepAIC', 'leapBackward', 'leapForward', 'leapSeq',
	];

	/** @var string[] */
	private const DATA_HUNGRY_IDS = [
		'dnn', 'mlp', 'mlpML', 'mlpWeightDecay', 'mlpWeightDecayML',
		'avNNet', 'nnet', 'monmlp', 'xgbDART',
		'FH.GBML', 'FIR.DM', 'FRBCS.CHI', 'FRBCS.W', 'FS.HGD',
		'GFS.FR.MOGUL', 'GFS.LT.RS', 'GFS.THRIFT', 'HYFIS', 'SLAVE',
		'WM', 'ANFIS', 'DENFIS',
	];

	/**
	 * Compute regime detection, curated installed presets, and per-package /
	 * cohort-level advisory warnings for the submitted dataset summary.
	 *
	 * @param array<string, mixed> $input
	 * @param array<int, array<string, mixed>> $installedPackages
	 * @return array<string, mixed>
	 */
	public static function advise(array $input, array $installedPackages): array {
		$nRows = isset($input['nRows']) && is_numeric($input['nRows'])
			? max(0, (int) $input['nRows'])
			: 0;
		$nFeatures = isset($input['nFeatures']) && is_numeric($input['nFeatures'])
			? max(0, (int) $input['nFeatures'])
			: 0;

		$outcomeMode = isset($input['outcomeMode']) && is_scalar($input['outcomeMode'])
			? strtolower(trim((string) $input['outcomeMode']))
			: 'classification';
		if (!in_array($outcomeMode, ['classification', 'regression', 'survival'], true)) {
			$outcomeMode = 'classification';
		}

		$nClasses = isset($input['nClasses']) && is_numeric($input['nClasses'])
			? max(1, (int) $input['nClasses'])
			: 2;

		$minClassCount = (isset($input['minClassCount']) && $input['minClassCount'] !== '' && is_numeric($input['minClassCount']))
			? max(0, (int) $input['minClassCount'])
			: null;

		$imbalanceRatio = (isset($input['imbalanceRatio']) && $input['imbalanceRatio'] !== '' && is_numeric($input['imbalanceRatio']) && (float) $input['imbalanceRatio'] > 0.0)
			? round((float) $input['imbalanceRatio'], 4)
			: null;

		$missingPct = isset($input['missingPct']) && is_numeric($input['missingPct'])
			? max(0.0, min(100.0, (float) $input['missingPct']))
			: 0.0;

		$nUniqueGroups = (isset($input['nUniqueGroups']) && $input['nUniqueGroups'] !== '' && is_numeric($input['nUniqueGroups']))
			? max(0, (int) $input['nUniqueGroups'])
			: null;

		$nEvents = (isset($input['nEvents']) && $input['nEvents'] !== '' && is_numeric($input['nEvents']))
			? max(0, (int) $input['nEvents'])
			: null;

		$partitionSplit = isset($input['partitionSplit']) && is_numeric($input['partitionSplit'])
			? max(50.0, min(95.0, (float) $input['partitionSplit']))
			: 75.0;

		$timeLimitMinutes = isset($input['timeLimitMinutes']) && is_numeric($input['timeLimitMinutes'])
			? max(1.0, min(1000.0, (float) $input['timeLimitMinutes']))
			: 5.0;

		$selectedPreProcess = [];
		if (isset($input['selectedPreProcess']) && is_array($input['selectedPreProcess'])) {
			foreach ($input['selectedPreProcess'] as $token) {
				if (is_string($token)) {
					$trimmed = trim($token);
					if ($trimmed !== '' && !in_array($trimmed, $selectedPreProcess, true)) {
						$selectedPreProcess[] = $trimmed;
					}
				}
			}
		}

		$usesGroupedUnits = ($nUniqueGroups !== null && $nUniqueGroups >= 2);
		$effectiveUnits = $usesGroupedUnits ? $nUniqueGroups : $nRows;
		$nTrainEst = max(1, (int) round($effectiveUnits * $partitionSplit / 100.0));
		$nTestEst = max(0, $effectiveUnits - $nTrainEst);
		$pOverN = $nTrainEst > 0 ? round($nFeatures / $nTrainEst, 2) : 0.0;

		$eligibleByInternalId = self::filterEligiblePackages($installedPackages, $outcomeMode, $nClasses);

		$detectedRegime = self::detectRegime(
			$outcomeMode,
			$nFeatures,
			$nTrainEst,
			$minClassCount,
			$imbalanceRatio,
			$nEvents
		);

		$hasImpute = false;
		foreach ($selectedPreProcess as $pp) {
			if (preg_match('/Impute$/i', $pp) === 1) {
				$hasImpute = true;
				break;
			}
		}
		$suggestedPreProcess = ($missingPct > 0.0 && !$hasImpute) ? ['medianImpute'] : [];

		$imbalancedPresetSampling = ($minClassCount !== null && $minClassCount >= 20) ? 'down' : 'smote';
		$suggestedImbalanceSampling = ($outcomeMode === 'classification' && $imbalanceRatio !== null && $imbalanceRatio >= 3.0)
			? $imbalancedPresetSampling
			: null;

		$presets = [];
		foreach (self::PRESETS as $presetId => $spec) {
			$candidates = $spec[$outcomeMode] ?? [];
			$packageIds = [];
			$packageDbIds = [];
			foreach ($candidates as $internalId) {
				if (isset($eligibleByInternalId[$internalId])) {
					$packageIds[] = $internalId;
					$dbId = isset($eligibleByInternalId[$internalId]['id']) ? (int) $eligibleByInternalId[$internalId]['id'] : 0;
					if ($dbId > 0) {
						$packageDbIds[] = $dbId;
					}
				}
			}

			$presetEntry = [
				'id' => $presetId,
				'label' => $spec['label'],
				'description' => $spec['description'],
				'packageIds' => $packageIds,
				'packageDbIds' => $packageDbIds,
				'count' => count($packageIds),
				'available' => count($packageIds) > 0,
				'recommended' => ($presetId === $detectedRegime),
				'suggestedPreProcess' => $suggestedPreProcess,
			];
			if ($presetId === 'imbalanced') {
				$presetEntry['suggestedImbalanceSampling'] = $imbalancedPresetSampling;
			}
			$presets[] = $presetEntry;
		}

		$packageWarnings = self::buildPackageWarnings(
			$eligibleByInternalId,
			$nTrainEst,
			$nFeatures,
			$minClassCount,
			$timeLimitMinutes
		);

		$cohortWarnings = self::buildCohortWarnings(
			$outcomeMode,
			$effectiveUnits,
			$nFeatures,
			$nTestEst,
			$pOverN,
			$minClassCount,
			$imbalanceRatio,
			$nEvents,
			$missingPct,
			$hasImpute
		);

		$regimeSummary = self::buildRegimeSummary(
			$detectedRegime,
			$outcomeMode,
			$nTrainEst,
			$nFeatures,
			$pOverN,
			$usesGroupedUnits,
			$minClassCount,
			$imbalanceRatio,
			$nEvents
		);
		$metrics = [
			'nRows' => $nRows,
			'nFeatures' => $nFeatures,
			'effectiveUnits' => $effectiveUnits,
			'usesGroupedUnits' => $usesGroupedUnits,
			'nTrainEst' => $nTrainEst,
			'nTestEst' => $nTestEst,
			'pOverN' => $pOverN,
			'nClasses' => $outcomeMode === 'classification' ? $nClasses : null,
			'minClassCount' => $outcomeMode === 'classification' ? $minClassCount : null,
			'imbalanceRatio' => $outcomeMode === 'classification' ? $imbalanceRatio : null,
			'nEvents' => $outcomeMode === 'survival' ? $nEvents : null,
			'missingPct' => round($missingPct, 2),
			'partitionSplit' => $partitionSplit,
			'timeLimitMinutes' => $timeLimitMinutes,
			'eligiblePackageCount' => count($eligibleByInternalId),
		];

		return [
			'regime' => $detectedRegime,
			'detectedRegime' => $detectedRegime,
			'regimeLabel' => self::PRESETS[$detectedRegime]['label'],
			'regimeSummary' => $regimeSummary,
			'rationale' => $regimeSummary,
			'outcomeMode' => $outcomeMode,
			'metrics' => $metrics,
			'cohortStats' => $metrics,
			'recommendedPresetId' => $detectedRegime,
			'suggestedPreProcess' => $suggestedPreProcess,
			'suggestedImbalanceSampling' => $suggestedImbalanceSampling,
			'presets' => $presets,
			'packageWarnings' => count($packageWarnings) === 0 ? (object) [] : $packageWarnings,
			'cohortWarnings' => $cohortWarnings,
		];
	}

	/**
	 * Filter installed packages to those compatible with the outcome mode and class cardinality.
	 * Note: ModelsPackages::getPackages(1) already filters by installed = 1 without selecting
	 * the column, so missing `installed` keys are accepted as installed.
	 *
	 * @param array<int, array<string, mixed>> $installedPackages
	 * @param string $outcomeMode
	 * @param int $nClasses
	 * @return array<string, array<string, mixed>>
	 */
	private static function filterEligiblePackages(array $installedPackages, string $outcomeMode, int $nClasses): array {
		$eligible = [];
		foreach ($installedPackages as $pkg) {
			if (!is_array($pkg)) {
				continue;
			}
			if (array_key_exists('installed', $pkg)) {
				$instVal = $pkg['installed'];
				$isInstalled = ($instVal === true) || (is_numeric($instVal) && (int) $instVal === 1);
				if (!$isInstalled) {
					continue;
				}
			}

			$internalId = isset($pkg['internal_id']) && is_scalar($pkg['internal_id'])
				? trim((string) $pkg['internal_id'])
				: '';
			if ($internalId === '' || $internalId === 'null' || strtolower($internalId) === 'null') {
				continue;
			}

			if (empty($pkg[$outcomeMode])) {
				continue;
			}

			if ($outcomeMode === 'classification' && $nClasses > 2 && self::hasTag($pkg['tags'] ?? null, 'Two Class Only')) {
				continue;
			}

			$eligible[$internalId] = $pkg;
		}
		return $eligible;
	}

	/**
	 * @param mixed $rawTags
	 * @param string $needle
	 * @return bool
	 */
	private static function hasTag($rawTags, string $needle): bool {
		if (is_string($rawTags)) {
			$decoded = json_decode($rawTags, true);
			$tags = is_array($decoded) ? $decoded : [];
		} elseif (is_array($rawTags)) {
			$tags = $rawTags;
		} else {
			return false;
		}

		foreach ($tags as $tag) {
			if (is_string($tag) && strcasecmp(trim($tag), $needle) === 0) {
				return true;
			}
		}
		return false;
	}

	private static function detectRegime(
		string $outcomeMode,
		int $nFeatures,
		int $nTrainEst,
		?int $minClassCount,
		?float $imbalanceRatio,
		?int $nEvents
	): string {
		if ($outcomeMode === 'survival') {
			if ($nFeatures >= max(15, 1.5 * $nTrainEst)) {
				return 'high_dim_omics';
			}
			if ($nTrainEst < 80 || ($nEvents !== null && $nEvents < 25)) {
				return 'small_n';
			}
			return 'clinical_tabular';
		}

		if ($nFeatures >= 1.5 * $nTrainEst && $nFeatures >= 10) {
			return 'high_dim_omics';
		}
		if ($nTrainEst < 80 || ($minClassCount !== null && $minClassCount < 15)) {
			return 'small_n';
		}
		if ($outcomeMode === 'classification' && $imbalanceRatio !== null && $imbalanceRatio >= 3.0) {
			return 'imbalanced';
		}
		if ($nTrainEst >= 80 && $nFeatures <= 50) {
			return 'clinical_tabular';
		}
		return 'nonlinear_interaction';
	}

	/**
	 * @param array<string, array<string, mixed>> $eligibleByInternalId
	 * @return array<string, array<int, array{code: string, severity: string, label: string, detail: string}>>
	 */
	private static function buildPackageWarnings(
		array $eligibleByInternalId,
		int $nTrainEst,
		int $nFeatures,
		?int $minClassCount,
		float $timeLimitMinutes
	): array {
		$smallNLookup = array_flip(self::SMALL_N_COLLAPSE_IDS);
		$unregLookup = array_flip(self::P_GE_N_UNREGULARIZED_IDS);
		$dataHungryLookup = array_flip(self::DATA_HUNGRY_IDS);

		$isSmallN = ($nTrainEst < 80 || ($minClassCount !== null && $minClassCount < 15));
		$isHighRatio = ($nFeatures >= max(3, 0.6 * $nTrainEst));
		$isDataHungryN = ($nTrainEst < 120);
		$timeBudgetMs = $timeLimitMinutes * 60000.0;
		$effectiveFeatures = max(1, $nFeatures);

		$warnings = [];
		foreach ($eligibleByInternalId as $internalId => $pkg) {
			$pkgWarnings = [];

			if ($isSmallN && isset($smallNLookup[$internalId])) {
				$pkgWarnings[] = [
					'code' => 'SMALL_N_COLLAPSE',
					'severity' => 'warning',
					'label' => 'May collapse on small N',
					'detail' => sprintf(
						'Single decision trees/rule learners frequently prune back to a single root node when estimated training units (%d)%s are small.',
						$nTrainEst,
						($minClassCount !== null && $minClassCount < 15) ? sprintf(' or minority class count (%d)', $minClassCount) : ''
					),
				];
			}

			$isQdaMinorityOverflow = in_array($internalId, ['qda', 'QdaCov'], true)
				&& $minClassCount !== null
				&& $nFeatures >= $minClassCount;
			if (($isHighRatio && isset($unregLookup[$internalId])) || $isQdaMinorityOverflow) {
				$detail = $isQdaMinorityOverflow
					? sprintf('Quadratic discriminant covariance estimation requires fewer predictors (%d) than samples in the smallest class (%d).', $nFeatures, $minClassCount)
					: sprintf('Unregularized parameter estimation becomes singular or unstable when predictors (%d) approach or exceed estimated training units (%d).', $nFeatures, $nTrainEst);
				$pkgWarnings[] = [
					'code' => 'P_GE_N_UNREGULARIZED',
					'severity' => 'danger',
					'label' => 'Unregularized at high P/N',
					'detail' => $detail,
				];
			}

			if ($isDataHungryN && isset($dataHungryLookup[$internalId])) {
				$pkgWarnings[] = [
					'code' => 'DATA_HUNGRY',
					'severity' => 'warning',
					'label' => 'Data-hungry learner',
					'detail' => sprintf('Neural, fuzzy-rule, or DART learners typically need more than 120 training units (estimated %d) to generalize reliably.', $nTrainEst),
				];
			}

			$timePerMillion = isset($pkg['time_per_million']) && is_numeric($pkg['time_per_million'])
				? (float) $pkg['time_per_million']
				: 0.0;
			if ($timePerMillion > 0.0) {
				$estimatedMs = $timePerMillion * $nTrainEst * $effectiveFeatures / 1000000.0;
				if ($estimatedMs > $timeBudgetMs) {
					$pkgWarnings[] = [
						'code' => 'EST_SLOW',
						'severity' => 'warning',
						'label' => 'May exceed time limit',
						'detail' => sprintf(
							'Estimated runtime (~%.1f min) exceeds the configured %.1f min per-model timeout.',
							$estimatedMs / 60000.0,
							$timeLimitMinutes
						),
					];
				}
			}

			if (count($pkgWarnings) > 0) {
				$warnings[$internalId] = $pkgWarnings;
			}
		}

		return $warnings;
	}

	/**
	 * @return array<int, array{code: string, severity: string, label: string, detail: string}>
	 */
	private static function buildCohortWarnings(
		string $outcomeMode,
		int $effectiveUnits,
		int $nFeatures,
		int $nTestEst,
		float $pOverN,
		?int $minClassCount,
		?float $imbalanceRatio,
		?int $nEvents,
		float $missingPct,
		bool $hasImpute
	): array {
		$warnings = [];

		if ($missingPct > 0.0 && !$hasImpute) {
			$warnings[] = [
				'code' => 'MISSING_WITHOUT_IMPUTATION',
				'severity' => 'warning',
				'label' => 'Missing values without imputation',
				'detail' => sprintf('Dataset contains %.1f%% missing values and no imputation transform is selected; consider adding medianImpute.', $missingPct),
			];
		}

		if ($effectiveUnits > 0 && $nTestEst < 10) {
			$warnings[] = [
				'code' => 'SMALL_HOLDOUT_SET',
				'severity' => 'warning',
				'label' => 'Very small hold-out test set',
				'detail' => sprintf('Estimated test set has only %d unit%s, giving wide confidence intervals for hold-out evaluation.', $nTestEst, $nTestEst === 1 ? '' : 's'),
			];
		}

		if ($outcomeMode === 'classification' && $imbalanceRatio !== null && $imbalanceRatio >= 3.0) {
			$recMethod = ($minClassCount !== null && $minClassCount >= 20) ? 'down-sampling' : 'SMOTE';
			$warnings[] = [
				'code' => 'CLASS_IMBALANCE',
				'severity' => 'warning',
				'label' => 'Marked class imbalance',
				'detail' => sprintf('Majority-to-minority ratio is %.2f:1; prefer balanced metrics (AUC/prAUC/F1) and consider %s.', $imbalanceRatio, $recMethod),
			];
		}

		if ($pOverN >= 1.5 && $nFeatures >= 10) {
			$warnings[] = [
				'code' => 'HIGH_DIMENSIONAL',
				'severity' => 'info',
				'label' => 'High-dimensional feature ratio',
				'detail' => sprintf('Feature-to-training ratio is P/N = %.2f (%d predictors); regularized or projection-based models are strongly favored.', $pOverN, $nFeatures),
			];
		}

		if ($outcomeMode === 'survival' && $nEvents !== null && $nEvents < 25) {
			$warnings[] = [
				'code' => 'LOW_EVENT_COUNT',
				'severity' => 'warning',
				'label' => 'Low survival event count',
				'detail' => sprintf('Only %d event%s recorded; use penalized Cox models to reduce overfitting.', $nEvents, $nEvents === 1 ? '' : 's'),
			];
		}

		return $warnings;
	}

	private static function buildRegimeSummary(
		string $regime,
		string $outcomeMode,
		int $nTrainEst,
		int $nFeatures,
		float $pOverN,
		bool $usesGroupedUnits,
		?int $minClassCount,
		?float $imbalanceRatio,
		?int $nEvents
	): string {
		$unitWord = $usesGroupedUnits ? 'independent groups' : 'samples';
		switch ($regime) {
			case 'high_dim_omics':
				return sprintf('Detected P >> N regime (%d features vs. ~%d training %s, P/N = %.2f) for %s.', $nFeatures, $nTrainEst, $unitWord, $pOverN, $outcomeMode);
			case 'small_n':
				if ($outcomeMode === 'survival' && $nEvents !== null && $nEvents < 25) {
					return sprintf('Detected small-sample survival regime (~%d training %s, %d observed events).', $nTrainEst, $unitWord, $nEvents);
				}
				if ($minClassCount !== null && $minClassCount < 15) {
					return sprintf('Detected small-sample regime (~%d training %s, minority class n = %d).', $nTrainEst, $unitWord, $minClassCount);
				}
				return sprintf('Detected small-sample regime (~%d training %s, %d features).', $nTrainEst, $unitWord, $nFeatures);
			case 'imbalanced':
				return sprintf('Detected imbalanced classification cohort (~%d training %s, ratio %.2f:1).', $nTrainEst, $unitWord, $imbalanceRatio ?? 3.0);
			case 'clinical_tabular':
				return sprintf('Detected structured clinical/tabular regime (~%d training %s, %d features) for %s.', $nTrainEst, $unitWord, $nFeatures, $outcomeMode);
			default:
				return sprintf('Detected moderate/large multi-feature regime (~%d training %s, %d features) suited to non-linear interaction models.', $nTrainEst, $unitWord, $nFeatures);
		}
	}
}
