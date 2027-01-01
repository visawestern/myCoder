import Foundation

package enum AppLocalizationKey: String, CaseIterable {
    // MARK: - Settings new localization keys
    // MARK: - Round 106 complete UI localization
    case settingsBackToWorkspace, settingsGeneralTitle, settingsAppThemeTitle, settingsAppThemeDescription
    case settingsAppThemeAuto, settingsAppThemeAutoDescription
    case settingsLanguageTitle, settingsLanguageDescription, settingsInterfaceZoomTitle, settingsInterfaceZoomDescription
    case settingsInheritTerminalTitle, settingsInheritTerminalDescription, settingsInputDropdownTitle, settingsInputDropdownDescription
    case settingsTerminalFontTitle, settingsTerminalFontDescription, settingsTerminalFontPlaceholder, settingsTerminalFontCurrentInherited
    case settingsTerminalFontCurrentOverride, settingsTabGeneral, settingsTabCodePreview, settingsTabModelSettings
    case settingsTabProviders, settingsTabSkills, settingsTabMCPServers, settingsTabPlugins
    case settingsTabCommands, settingsTabIndexing, settingsTabAgent, settingsTabUsage, settingsCodePreviewTitle
    case settingsLightCodeThemeTitle, settingsLightCodeThemeDescription, settingsDarkCodeThemeTitle, settingsDarkCodeThemeDescription
    case settingsShowLineNumbersTitle, settingsShowLineNumbersDescription, settingsWrapLongLinesTitle, settingsWrapLongLinesDescription
    case settingsNumberDecreaseAccessibility, settingsNumberIncreaseAccessibility
    case settingsCodeFontSizeTitle, settingsCodeFontSizeDescription, settingsModelSettingsTitle, settingsModelSettingsDescription
    case settingsSkillsTitle, settingsSkillsDescription, settingsSearchSkillsPlaceholder, settingsNoSkillsInstalled
    case settingsNoSkillsInstalledSubtitle, settingsMCPServersTitle, settingsMCPServersDescription, settingsSearchMCPServersPlaceholder
    case settingsNoMCPServersConfigured, settingsNoMCPServersConfiguredSubtitle, settingsPluginsTitle, settingsPluginsDescription
    case settingsSearchPluginsPlaceholder, settingsNoPluginsInstalled, settingsNoPluginsInstalledSubtitle, settingsEnabled
    case settingsDisabled, settingsCommandsTitle, settingsCommandsDescription, settingsSearchCommandsPlaceholder
    case settingsNoUserCommands, settingsNoUserCommandsSubtitle, settingsIndexingTitle, settingsIndexingCodebaseTitle
    case settingsIndexNewFoldersTitle, settingsIndexNewFoldersDescription, settingsIndexRepositoriesTitle, settingsIndexRepositoriesDescription
    case settingsStorageTitle, settingsUsageTitle, settingsUsageSubtitle, settingsUsageTimeRange
    case settingsUsageTotalTokens, settingsUsageTotalCost, settingsUsageMessages, settingsUsageActiveDays
    case settingsUsageDatabaseSize, settingsUsageFavoriteModel, settingsUsageFavoriteModelSubtitle, settingsUsageByModel
    case settingsUsageNoData, settingsLocalProvidersTitle, settingsLocalProvidersDescription, settingsLocalProvidersAddressPlaceholder
    case settingsLocalProvidersAutoDetect, settingsLocalProvidersDetecting, settingsLocalProvidersAdded, settingsLocalProvidersAdd
    case settingsLocalProvidersEnabled, settingsLocalProvidersDisabled, settingsProvidersTitle, settingsProvidersDescription
    case settingsProvidersStatsProviders, settingsProvidersStatsModels, settingsProvidersSearchPlaceholder, settingsProvidersAdd
    case settingsProvidersNoProviders, settingsProvidersModelsCount, settingsProvidersToolsEnabled, settingsProvidersACPEnabled
    case settingsProvidersRemove, settingsConfirm, settingsCancel, settingsRemove
    case settingsDelete, settingsArchive, settingsRestore, settingsFindNewPath
    case settingsExportBackup, settingsImportBackup, settingsCompress, settingsArchiveNow
    case settingsDeleteOlderThan, settingsTypeNameToConfirm, settingsDeleteProjectDescription, settingsStorageQuotaExceeded
    case settingsStorageQuotaDescription, settingsStorageQuotaArchiveInactive, settingsNoProjectsRegistered, settingsActive
    case settingsArchived, settingsOrphaned, settingsAutoArchiveDescription, settingsArchiveAfter
    case settingsCleanupTitle, settingsCleanupDeleteChatsOlderThan, settingsDeleteButton, settingsDeleteAllArchivedChats
    case settingsCompressDatabase, settingsResetStorageTitle, settingsResetAppCache, settingsClearAppCache
    case settingsArchiveInactive, terminalTab, gitTab, terminalWelcome
    case terminalHelpHint, terminalHelpOutput, terminalCommandNotFound, gitToolsTitle
    case subagentsTitle, gitChanges, gitNoChanges, gitBranch
    case subagentBackToParent, locSubagentChatReadOnly
    case locExpectedTaskPending, locExpectedTaskAssessing, locExpectedTaskParallel, locExpectedTaskVerifying
    case locExpectedTaskDeferred, locExpectedTaskInline, locExpectedTaskDone, locExpectedTaskFailed
    case locExpectedTaskCancelled, locExpectedTaskInterrupted
    case locExpectedTaskMaxParallel, locExpectedTaskMaxPerChat
    case locExpectedTaskVerifyRequired, locExpectedTaskVerifyRequiredDescription
    case locGoalWave, locGoalNext
    case locWorkerWorktreesEnabled, locWorkerWorktreesEnabledDescription
    case gitCommit, gitCommitAuto, gitCommitCustom, gitReviewPush
    case gitPublish, gitPublishTitle, gitRepoName, gitInitTitle
    case gitVisibility, gitPublic, gitPrivate, gitInitialize
    case gitPublishToGithub, gitBusyRetrying, gitInstallGHTitle, gitInstallGHSubtitle
    case gitInstallGHButton, gitSignInTitle, gitSignInSubtitle, gitSignInButton
    case gitCreateAndPush, gitCancel, gitInitSubtitle, gitReviewComment
    case gitReviewCommentPlaceholder, gitReviewSummary, gitCommitAndPush, gitOpenGitHubDocs
    case planTitle, noStepsYet, completedSteps, waitingSteps
    case appDisplayName, statusBarIdle, statusBarGenerating, statusBarProcessing
    case newProjectTitle, newProjectName, newProjectFolder, newProjectChooseFolder
    case newProjectCreate, newProjectCancel, notificationsTitle, notificationsEmpty
    case locProjectlessWriteTitle, locProjectlessWriteBody, locProjectlessWriteCreate
    case locProjectlessWriteFolder, locProjectlessWriteNotice, locProjectReboundNotice
    case notificationsEmptySubtitle, workspacesTitle, noTasksYet, justNow
    case storageTabTitle, storageStatsTitle, storageDatabaseSize, storageSnapshotSize
    case storageMessageCount, storageActiveSessions, storageArchivedSessions, cleanupTitle
    case deleteChatsOlderThan, deleteChats7Days, deleteChats30Days, deleteChats90Days
    case deleteChats180Days, deleteChats1Year, deleteChatsConfirmTitle, deleteChatsConfirmMessage
    case deleteButton, cancelButton, deleteAllArchivedChats, compressDatabase
    case resetStorageTitle, resetAppCache, resetAppCacheConfirmTitle, resetButton
    case resetFullDatabase, resetFullDatabaseConfirmTitle, resetAppCacheWarning, resetFullDatabaseWarning
    case resetPlanPathsTitle, resetStorageIncomplete, archiveNow, loc180Days, locActiveChats
    case locActiveDays, locAdd, locAddAnotherAccount, locAddFilesMycodercommands
    case locAddProvider, locAddProvider1, locAdjustTheDefaultFontSizeUsedCodePreviews, locApiKey
    case locAppUsage, locArchiveAfter, locArchived, locArchivedProjects
    case locArchivedProjects1, locAutoarchive, locAutomaticallyIndexAnyNewFoldersWithFewerThan500, locAutomaticallyIndexRepositoriesSpeedGrepSearches
    case locBack, locBaseUrl, locBrowseTheLibraryAndInstallMcpServersOneClickCon, locBrowseTheLibraryAndInstallSkillsOneClickManageL
    case locCannotPreviewImage, locChanges, locChanges1, locCleanup
    case locClearAll, locClose, locCloseAllChatTabs, locCloseOtherChatTabs, locCloseTab, locCloseTabsToRight, locGoToChat, locCodeFontSize, locCodePreview
    case locCodebase, locCommands, locCommandsSubtitle, locBuiltInCommands
    case locCustomCommands, locNewCommand, locAddCommand, locEditCommand
    case locCommandName, locCommandTemplate, locCommandPlaceholdersHint, locCommandBodyEmptyWarning
    case locCommandSettingsUnavailable
    case locDeleteCommandConfirmation, locConfiguration, locConfigureModelProvidersAndManageAvailableModels, locConfirmAndAdd
    case locConnectLocalAgentInstanceAnotherHost, locConnectTheLocalAgentAddCustomProvider, locConnectTheLocalAgentAddCustomProviderGetStarted, locCopyAll
    case locRawText, locFormatted, locCreate, locCreateProject
    case locCreatePullRequest, locCustom, locCustomModels, locDarkCodeTheme
    case locDatabase, locDatabaseSize, locDays, locDays1
    case locDays2, locDays3, locDays4, locDefault
    case locDeleteChatsOlderThan, locDescriptionOptional, locDetails, locDisableForLocalModelsProvidersThatDontNeedAuthe
    case locDisplayLineNumbersCodePreviews, locEdit, locEnableAgentCoderProtocol, locEnableAgentCoderProtocolForAutonomousCodingTask
    case locEnableDisableInstalledPluginsPluginsBundleSkill, locEnableFunctiontoolCallingSupport, locEnableFunctiontoolCallingSupportForThisProvider, locEscClose
    case locExistingChromeCookies, locFavoriteModel, locFolder, locHttpProxy
    case locImagePreview, locInactiveChatsAreAutomaticallyArchivedAfterTheSe, locIndexNewFolders, locIndexRepositoriesForInstantGrep
    case locIndexing, locKeep, locLibrary, locLightCodeTheme
    case locLoadingChat, locLoadingMessages, locLoadingOlderMessages, locLocalProviders
    case locLocalStrataHTTPAPI
    case locManageCustomModelProvidersAndViewServerconnecte, locManageMycoderAgentCommandFilesCommandsCanInvoke, locManagedBrowser, locMcpServers
    case locMessages, locMycoder, locModel, locModelDetails
    case locModelEffortAreChosenTheChatInputAfterConnecting, locModelSettings, locInternalModels, locInternalModelsDescription
    case locAddInternalModel, locNoInternalModels, locPlannerNoInternalModelTitle, locPlannerNoInternalModelBody
    case locGoalNeedsInternalModel
    case locContextModeNormal, locContextModeNormalDescription, locContextModeOrchestrator, locContextModeOrchestratorDescription
    case locInternalModelsHint, locInternalModelBadge, locInternalModelBadgeHelp, locMarkAsInternalModel
    case locUnmarkAsInternalModel, locInternalModelUnavailable, locMoveUp, locMoveDown
    case locFree, locModels, locModels1, locModelsForThisProvider
    case locModelsLoaded, locModelID, locRenameModel, locCloneModel
    case locEnableModel, locDisableModel, locDeleteModel, locAddCustomModel
    case locEditProvider, locAllModelsAssigned, locUnavailable, locName
    case locNewProject, locNext, locNotifications, locNotifications1
    case locNow, locOpenFolder, locOpenFullStoragePanel, locOrphanedPathMissing
    case locRemoveOrphanedRecords, locRemoveOrphanedRecordsHelp, locAlertRemoveOrphanedRecords, locRemoveOrphanedRecordsMessage
    case locOverview, locParametersAvailable, locPerProject, locPickProviderTheLeftViewItsConnectionAndSettings
    case locPickServerFromTheLibraryAboveAndTapInstall, locPickSkillFromTheLibraryAboveAndTapInstall, locPlugins, locPluginsLiveUnderMycoderplugins
    case locProjectName, locProjects, locProjectsRegisteredYet, locProviderSelected
    case locProviderType, locProviders, locProvidersConfigured, locProvidersModels
    case locProvidersYet, locRemoteConnection, locRemove, locRetry
    case locRouteModelMcpCommandtoolAndAppRendererEgressTra, locRunModelsLocallyViaOllamaOpencodeMycoderCliserv, locSearch, locSelectProviderFirst
    case locShowLineNumbers, locSkills, locSnapshots, locStorageDatabase
    case locMigrationBackupsKept, locLocalQuotaWindowUntil
    case locStorageQuotaExceeded, locSwitchPlanAgent, locSystemPrompt, locTaskCompletionsAndSystemAlertsWillAppearHere
    case locTasksYet, locTestConnection, locThemeUsedForCodeBlocksWhileTheInterfaceDarkMode, locThemeUsedForCodeBlocksWhileTheInterfaceLightMod
    case locThinking, locThisWillPermanentlyDeleteAllArchivedChatsAndThe, locTimeRange, locTitle
    case locToolsUnavailableForCurrentModel, locToolsUnavailableForTheCurrentModelProvider, locToolsUnavailableForThisModel, locAddAttachment
    case locAddPhoto, locInsertMention, locInsertCommand, locInsertSession
    case locTotal, locTotalCost, locTotalTokens, locTransmit
    case locUrl, locUsage, locUsage1, locUsageDataForTheSelectedPeriod
    case locUseFreeWebModelsKimiQwenChatgptThroughControlle, locWebProvidersBrowser, locWrapLongContentInsideThePreviewAreaAutomaticall, locWrapLongLines
    case locYear, locRemoveProvider, locSelect, locParameters
    case locCopyInfo, locNewTask, locOpenProject, locFilterWorkspaces
    case locNoWorkspaces, locCollapse, locSearchCommands, locSearchPlugins
    case locSearchSkills, locSearchMCPServers, locSearchProviders, locEnable
    case locDisable, locEnabled, locDisabled, locAdded
    case locSaveConfiguration, locRefreshModels, locRefreshWebModels, locWebSession
    case locCustomProvider, locLocalAgent, locConfigure, locConnect
    case locDisconnect, locAutoDetect, locDetecting, locSave
    case locLeaveBlankDirect, locAll, locSelectProviderToBrowse, locStartLocalAgent
    case locYes, locNo, locSupported, locNotSupported
    case locPer1KTokens, locToolResultFixOn, locToolResultFixOff, locConnectionSuccess
    case locWebLoginTitle, locWebDetectModels, locWebDetectModelsHelp
    case locWebConfirmLogin, locWebConfirmLoginHelp
    case locWebDetecting, locWebModelsFound, locWebNoSelector, locShowInFinder
    case locStop, locModelPlaceholder, locVariantPlaceholder, locManageModels
    case locManageProviders, locHost, locPort, locNoVariants
    case locSearchWorkspaces, locSelectWorkspace, locPlanModeUnavailable, locProvider
    case locModelParameters, locParametersFor, locStopGeneration, locSendMessage
    case locSendNow, locQueueMessage, locEditQueuedMessage, locDeleteQueuedMessage
    case locSendParameterNotRecorded
    case locSendParameterRecordedBlank
    case locPointContext, locPointContextDescription, locLocalQueryPlanner, locLocalQueryPlannerDescription
    case locCompilingPointContext, locShowCompiledContext, locCompiledContextTitle, locContextAssemblyLog
    case locContextActionsCount, locContextRequestLabel, locContextProcessingLabel, locContextResultLabel
    case locContextStatusRunning, locContextStatusDone, locContextStatusWarning, locContextStatusFailed
    case locContextStatusSkipped, locModelSwitchCompactionTitle, locModelSwitchCompactionStop, locModelSwitchCompactionRollback
    case locModelSwitchCompactionRetry, locModelSwitchCompactionChooseModel, locModelSwitchCompactionDismiss, locModelSwitchCompactionPending
    case locModelSwitchCompactionRunning, locModelSwitchCompactionCompacted, locModelSwitchCompactionCancelled, locModelSwitchCompactionFailed
    case locModelSwitchCompactionRolledBack, locModelSwitchCompactionDetails, locModelSwitchCompactionNoAlternative, locModelSwitchCompactionModelFormat
    case locContextCompilationFailed, locMemorySaved, locMemoryFailed, locMemoryUsage
    case locMemoryLoadFailed, locLedgerFailed, locAccessAskBefore, locAccessEditAuto
    case locAccessFull, locAccessAskBeforeDesc, locAccessEditAutoDesc, locAccessFullDesc
    case locModeBuild, locModePlan, locModeCompose, locToolCallDelay
    case locKeepalive, locTransport, locGitHubCliNotInstalled, locAddModel
    case locWebNoSelectorYet, locWebInputNotFound, locWebModelListFailed
    case locWebLoadedModels, locWebRefreshFailed, locWebEffortNoSelector
    case locWebEffortInputNotFound, locWebEffortReadFailed, locWebLoadedEffort, locWebEffortRefreshFailed
    case locCaptchaSolveNote, locWebSessionExpired, locWebSessionTooLong
    case locWebNewSessionStarted, locWebModelNote, locWebEffortNote, locWebPromptSplit
    case locWebToolCall, locWebToolResult, locWebIterationLimit, locWebEmptyResponse
    case locWebProviderError, locWebModelInjectionFailed, locWebEffortNotFound, locWebModelNotFound
    case locWebModeNotFound, locWebCannotOpen, locWebRestoreSessionFailed, locWebCannotReadImage
    case locEmptyInput, locModeSwitched, locPlanNotSupported, locEffortLow
    case locEffortMedium, locEffortHigh, locThinkingMode, locFeatureModes
    case locAuto, locThink, locFast, locDeepResearch
    case locCreateImage, locCreateVideo, locWebDev, locTools
    case locMore, locUpload, locSlides, locSwarm
    case locInstant, locK3, locK3Swarm, locThinkingEffort
    case locPickerTitle, locPickerSelector, locPickerTag, locPickerClass
    case locPickerText, locUseAsModelSelector, locTosViolation, locModelsCount
    case locActiveCount, locArchivedCount, locMessageCount, locWebNoModels
    case locGenerationStopped, locTaskCompletedMessage, locResult, locArguments
    case locCompleted, locRunning, locResend, locResendConfirm, locResendTitle, locCopied, locLoadingResult, locResultUnavailable
    case locLines, locNewTaskSidebar, locMarkAllRead, locSelectFolder, locRawResponseEvents
    case locConfigured, locLogin, locConnecting, locChooseFolder
    case locMyProject, locShortSummary, locWhatChanged, locBranchName
    case locCreateNewBranch, locViewImage, locIgnore, locRestoreFromBackup
    case locConnected, locDisconnected, locUndoLastFileChange, locGoal
    case locGoalTitle, locGoalRefresh, locGoalNew, locGoalNewPlaceholder
    case locGoalAdd, locGoalEmpty, locGoalCreate, locGoalRunning
    case locGoalPaused, locGoalDone, locGoalError, locGoalCreated
    case locGoalStepsDone, locGoalPlanHint, locGoalPlan, locGoalStart
    case locGoalPause, locGoalResume, locGoalDeleteQuestion, locGoalDelete
    case locGoalCancel, locGoalDeleteHint, locGoalEdit, locGoalEditTitle
    case locGoalSave, locGoalFullPrompt, locGoalTitlePlaceholder, locGoalNoneInChat, locOrchestratorAnswered
    case locOrchestratorThinking, locOrchestratorThinkingRetry, locOrchestratorNoAnswer, locOrchestratorDetails
    case locOrchestratorEvidenceIncomplete
    case locTurnStepLimitReached
    case locGoalStop, locGoalStopHint, locGoalDeleteConfirm
    case locTerminalTitle, locTerminalEmpty, locTerminalOpen, locTerminalCancel
    case locTerminalCopyCommand, locTerminalCopyOutput, locTerminalRemove, locTerminalCopied
    case locTerminal, locCopyChat, locPickElement, locNotConfigured
    case locBrowser, locBrowserShow, locBrowserHide
    case locChromecast, locChromecastHint, locChromecastNoPicture, locChromecastBadFrame
    case locBrowserOpenFileFailed, locBrowserInputWrongActiveTab
    case locBrowserTabs, locBrowserTabLimit, locBrowserOpenLocalFile, locBrowserChooseOrStart
    case locPanelCollapseSection, locPanelExpandSection, locPlanOpenFull, locBackgroundFinished
    case locConnectionFailed, locRequiresAPIKey, locEnableToolCalling, locEnableACP
    case locToolAndQuotas, locInteractiveQuestion
    case locAPIKeyPool, locAPIKeyAdd, locAPIKeyRemove, locAPIKeyPlaceholder
    case locAlertRemoveSkill, locAlertRemoveMCPServer, locUpdate, locUpdateAvailable
    case locInstall, locUninstall, locRequires, locDependenciesSatisfied
    case locDependenciesMissing, locNote, locAlertDeleteOldChats, locAlertDeleteArchivedChats
    case locAlertDeleteProject, locFindNewPath, locDeleteRecord, locDeleteProjectHelp
    case locLast7Days, locLast30Days, locGitHubLight, locGitHubDark
    case locOneLight, locOneDark, locSolarizedLight, locSolarizedDark
    case locDracula, locTypeToConfirm, locConfirmAndAdd1, locCancel
    case locDelete, locResetButton, locAlertDeleteMCPMessage, locAlertDeleteSkillMessage
    case locDeleteChatsConfirmMessage, locInstalledCount, locArchiveNow, locArchiveInactiveDays
    case locArchiveInactive, locBulkArchiveHelp, locClearAppCache, locQuotaWarning
    case locFindNewPath2, locRelink, locFindProjectFolder, locExportBackup
    case locRestoreBackup, locExportBackupPrompt, locRestoreBackupPrompt, locDeleteProjectHelp2
    case locCompressProjectHelp, locExportBackupHelp, locRestoreBackupHelp, locNone
    case locParamContext, locParamOutput, locParamReasoning, locParamTools
    case locParamPlan, locParamCost, locParamVariants, locParamProvider
    case locParamContextLength, locParamPlanMode, locSelectProviderToBrowseModels, locStartLocalAgentOrCheck
    case locArchive, locRestore, locNoUserCommands, locNoPluginsInstalled
    case locNoSkillsInstalledYet, locNoMCPServersConfigured, locSearchLanguage, locOtherAnswer
    case locSkillRegistryEntryMissing
    case locCaptchaVerification, locCaptchaInstruction, locChangeLoginSession
    case locDetectedCount, locDetectionFailed, locDetectModels, locDetectModelsHelp
    case locRefreshEffortHelp, locRemoveWebProvider, locRemoveWebProviderConfirm, locSavedSessionDeleted
    case locDetectedModelsCount, locDetectedModels, locHideDetectedModels, locShowDetectedModels
    case locRemoveUnavailableDetection, locEffort, locNoEffort, locParams
    case locEffortNotDetected, locSelectorAvailable, locInAppBrowser, locBuiltInBrowserDetection
    case locBrowserDetectionHelp, locFastDOMDetectionHelp
    case locNoSelectorFound, locNoModelsFound, locNoReadablePageText, locAIDetectionFailed
    case locNoModelNamesReturned, locAICandidateVerification, locProviderMetadata, locNoModelMetadata
    case locVisionInput, locImageGeneration, locEffortLevels, locManualMetadata
    case locResetMetadata, locLiveWebProfile, locNoParameterControls, locDetectedDefaults
    case locDetectedLabels, locTemperature, locMaxTokens, locTopP
    case locSystemPromptOverride, locBlankValuesProviderDefaults, locResetParameters, locSaveParameters
    case locUseNumericParameters, locTemperatureRange, locMaxTokensRange, locTopPRange
    case locSortModels, locFilterModels, locNoModelsMatchFilter, locModelsCountOf
    case locAllModels, locModelCount, locAvailableCount, locProviderParameters
    case locChooseFromList, locFreeModelsPrivacy, locLiveFreeModels, locNoEligibleFreeModels
    case locSwitchFreeModel, locUnlockSelectedModel, locLockSelectedModel, locModelLocked
    case locAutomaticFallbackEnabled, locModelLockedDescription, locAutomaticFallbackDescription, locSystemPromptSentBeforeRequest
    case locSavePrompt, locRefreshCatalog, locRefreshing, locUpdated
    case locEndpoint, locProtocol, locAccess, locFallback
    case locAnonymousNoKey, locRateLimitOrFailures, locOpenCodeZenDescription, locOnlineFreeModels
    case locOfflineCatalogUnavailable, locLoadingLiveCatalog, locFreeBadge, locStorageImportReplace
    case locStorageImportWarning, locStorageExportConfiguration, locStorageImportConfiguration, locCancelDeletion
    case locStorageBulkDeletedChats, locStorageBulkDeleteFailedScopes
    case locProjectRegistryDeletionWarning, locOK, locAllWorkspaces, locProjectFiles
    case locSearchTasks, locCollapseWorkspaces, locExpandWorkspaces, locWorkspaceActions
    case locSortWorkspaces, locHideWorkspaceSearch, locShowWorkspaceSearch, locShowGrid
    case locShowList, locCopy, locCut, locPaste
    case locSelectAll, locTemplates, locEffortValue, locCloseModelParameters
    case locSortName, locSortContext, locSortReasoning, locSortTools
    case locProviderNameExample, locProviderNameOptional, locEndpointExample, locContextValue
    case locLock, locUnlock, locReplaceAppConfiguration, locDeletingProjectData
    case locProjectDatabaseCorrupted, locNoBackupFound, locDatabaseRestored, locRestoreFailed
    case locIntegrityCheckFailed, locProjectPathPlaceholder, locChooseProjectFolder, locActions
    case locFreeModelRateLimitMessage, locFreeModelSwitchedMessage, locTaskCompleteMessage, locGitOperation
    case locPreviousModel, locAnotherFreeModel, locProviderError, locFreeModelRateLimited
    case locServerDisconnected, locServerConnected, locSessionBusy, locNewBranchName
    case locFileAttached, locFilesAttached, locPhotoAttached, locPhotosAttached
    case locWebModelsFoundCount, locApiEndpointURL, locInvalidEndpoint
    case locNoZenKeyDescription, locOpenCodeZen, locMessagesCount, locCustomProviders
    case locBuiltInProviders, locAddOrSelectOpenCodeZen, locOpenCodeZenApiKeyOptional, locSecretKeyPlaceholder
    case locFreeModelSwitched, locTaskComplete, locResponseStopped, locLocalAgentConnectionLost
    case locConnectedLocalAgent, locSessionBusyMessage, locFind, locActive
    case locClear, locHide, locShow
    case locGoalVerdictReportedComplete, locGoalVerdictReportedIncomplete
    case locGoalVerdictIndependenceUnestablished, locGoalVerdictShowDetails
    case locGoalVerdictReportedGaps, locGoalVerdictReportedReason
    case locDestructiveCommandTitle, locDestructiveCommandWarning, locDestructiveRunAnyway
    case locSkillCatalogCategory, locSkillCatalogUpdated, locSkillCatalogVersion, locSkillCatalogSource
    case locSkillCatalogNotRecorded, locSkillCatalogVerificationNotRecorded
    case locSkillCatalogDeclaredRequirements, locSkillCatalogNoneListed
    case locSkillCatalogCompareVersions, locSkillCatalogNoOtherVersions, locSkillCatalogHistoryUnavailable
    case locSkillCatalogCatalogEntry, locSkillCatalogFirstVersion, locSkillCatalogSecondVersion
    case locSkillCatalogChooseVersion, locSkillCatalogChooseDistinctVersions, locSkillCatalogDeclaredAuthor
    case locSkillCatalogDeclaredEditedAt, locSkillCatalogDeclaredVerifiedAt
    case locSkillCatalogReferenceOnly, locSkillCatalogReferenceDescription
    case locSkillCatalogMatches, locSkillCatalogNoMatches, locSkillCatalogReferenceUnavailable
    case locSkillCatalogPageRange, locSkillCatalogPreviousPage, locSkillCatalogNextPage, locSkillCatalogInvalidCards
}
