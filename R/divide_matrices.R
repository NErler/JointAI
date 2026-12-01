# split the data into matrices and obtain other relevant info for the further
# steps
divide_matrices <- function(
  data,
  fixed,
  random = NULL,
  analysis_type,
  auxvars = NULL,
  scale_vars = NULL,
  refcats = NULL,
  models = NULL,
  timevar = NULL,
  no_model = NULL,
  nonprop = NULL,
  rev = NULL,
  ppc = TRUE,
  shrinkage = FALSE,
  warn = TRUE,
  mess = TRUE,
  df_basehaz = 6,
  rd_vcov = rd_vcov,
  ...
) {
  # id's and groups ------------------------------------------------------------
  idvar <- extract_grouping(random, warn = warn)

  # re-format data for survival with time-varying covariates:
  # the time variables of the longitudinal measurements and the survival times
  # are merged. The original column with survival times is retained and used in
  # the model, but the covariate value at the event time must be imputed.
  data <- reformat_longsurvdata(
    data,
    fixed,
    random,
    timevar = timevar,
    idvar = idvar
  )

  # structure of the data: the groupings of the rows and the ranks and nesting
  # of the grouping levels, computed once and used in all following steps
  # (groupings and levels sorted from the highest to the lowest level, so that
  # higher levels, which contain the "(Intercept)", appear first in the linear
  # predictor)
  #TODO: remove this sorting? Maybe better assure intercept is column 1
  # when creating the design matrices.
  data_structure <- get_data_structure(data, idvar)
  groups <- data_structure$groups
  group_lvls <- data_structure$group_lvls

  # outcome --------------------------------------------------------------------
  # extract the outcomes from the fixed effects formulas
  outcomes <- get_outcome_data(
    fixed,
    data = data,
    data_structure = data_structure,
    analysis_type = analysis_type
  )

  # name the elements of fixed:
  fixed <- outcomes$fixed
  names(random) <- names(fixed)

  # an outcome must vary within the grouping variables of its random effects
  check_outcome_varies_within_groups(fixed, random, data)

  #FIXME: Continue refactoring functons here!
  # in case of last-observation-carried forward: the value of the time-varying
  # covariates at the event times is filled in
  if (analysis_type == "coxph" && length(groups) > 1 && !is.null(timevar)) {
    data <- fill_locf(data, fixed, random, auxvars, timevar, groups)
  }

  # levels and other properties of all variables (after last observation
  # carried forward: the filled-in values count as observed)
  data_structure$variables <- get_variable_table(
    data,
    data_structure,
    vars = intersect(
      all_vars(fixed, remove_grouping(random), auxvars, timevar, names(models)),
      names(data)
    )
  )

  # warn about variables whose observed values are constant within the groups
  # of a higher level while some groups are only partly observed
  if (warn) {
    warn_apparent_levels(find_apparent_levels(data, data_structure))
  }

  # * model types --------------------------------------------------------------
  models <- get_models(
    fixed = fixed,
    random = random,
    data = data,
    timevar = timevar,
    auxvars = auxvars,
    no_model = no_model,
    models = models,
    warn = warn,
    data_structure = data_structure
  )

  # * outcomes -----------------------------------------------------------------
  Y <- cbind(
    outcomes_to_mat(outcomes),
    prep_covoutcomes(data[setdiff(
      names(models),
      c(
        outcomes$outnams,
        names(outcomes$outnams)
      )
    )])
  )

  # reference categories -----------------------------------------------------
  refs <- get_refs(c(fixed, auxvars), data, refcats, warn = warn)

  # the design-matrix columns are identified by name: dummy variables must not
  # have the name of another variable or dummy variable (#75)
  check_dummy_names(refs, varnames = all_vars(fixed, random, auxvars, timevar))

  # for (i in names(refs)) {
  #   data[, i] <- relevel(factor(data[, i], ordered = FALSE),
  #                        as.character(refs[[i]]))
  # }
  #

  # covariates -----------------------------------------------------------------
  # * preliminary design matrix ------------------------------------------------
  X <- model_matrix_combi(
    fmla = c(fixed, auxvars),
    data = data,
    refs = refs,
    terms_list = get_terms_list(
      fmla = c(fixed, auxvars),
      data = data
    )
  )

  # add auxiliary variables
  # - dummies for categorical variables
  # - timevar for survival model with time-varying covariates
  av <- sapply(all_vars(remove_lhs(fixed)), function(i) {
    if (i %in% names(refs)) {
      all(attr(refs[[i]], "dummies") %in% colnames(X))
    } else {
      i %in% colnames(X)
    }
  })

  add_to_aux <- c(timevar, names(av[!av]))

  # The extended formula is built from text, so it would get the evaluation
  # frame of this function as environment. It is stored in the fitted object
  # (as `auxvars` and in `terms_list`), and the frame holds the data and all
  # design matrices. Use the environment of the user's `auxvars` instead, or,
  # without `auxvars`, that of the (first) fixed effects formula.
  auxvars_env <- if (inherits(auxvars, "formula")) {
    environment(auxvars)
  } else {
    environment(fixed[[1L]])
  }

  auxvars <- if (is.null(auxvars)) {
    if (length(add_to_aux) > 0) {
      as.formula(paste("~", paste0(add_to_aux, collapse = " + ")))
    }
  } else {
    as.formula(paste0(
      c(deparse(auxvars, width.cutoff = 500L), add_to_aux),
      collapse = " + "
    ))
  }
  if (!is.null(auxvars)) {
    environment(auxvars) <- auxvars_env
  }

  # design matrix with updated auxiliary variables
  terms_list <- get_terms_list(
    fmla = c(fixed, unlist(remove_grouping(random)), auxvars),
    data = data
  )
  X2 <- model_matrix_combi(
    fmla = c(fixed, unlist(remove_grouping(random)), auxvars),
    data = data,
    refs = refs,
    terms_list = terms_list
  )
  # model_matrix_combi() adds the variables of the model frames of the later
  # formulas (e.g., auxvars, other sub-models) that are not yet a column, with
  # data.matrix(), which codes factors 1, 2, ... (the dummies from
  # model.matrix() are 0/1); binary factors have to be 0/1, as the factors
  # with a model in Y
  X2 <- recode_binary_factor_columns(X2, data)

  # The design matrix only has an intercept column if one of the formulas has
  # an intercept. The covariate models need it also when the analysis model
  # has none (each linear predictor selects its columns by name, so the
  # analysis model is not affected).
  if (!"(Intercept)" %in% colnames(X2)) {
    X2 <- cbind("(Intercept)" = 1, X2)
  }

  # combine covariate design matrix with outcome design matrix
  MX <- cbind(Y, X2[, setdiff(colnames(X2), colnames(Y)), drop = FALSE])
  MX <- MX[, unique(colnames(MX))]

  # describe all columns in one table; it also has the columns that computed
  # interactions need, but that no formula has (e.g., b20 in b2:c2): add their
  # values, computed in R, at the end of the design matrix
  column_table <- get_column_table(
    terms_list = terms_list,
    outcomes = outcomes,
    models = models,
    refs = refs,
    data = data,
    data_structure = data_structure
  )
  # Temporary: not in joint models, until their quadrature part (M_lvlonegk)
  # uses the added columns; until then, interactions whose parts are not
  # columns give an error there.
  if (any(vapply(fixed, attr, character(1L), "type") == "JM")) {
    column_table <- column_table[!column_table$added, , drop = FALSE]
  }
  MX <- cbind(
    MX,
    get_added_column_values(
      column_table,
      data = data,
      envir = environment(terms_list[[1L]])
    )
  )

  # identify levels of all variables
  # Mlvls <- apply(MX, 2, check_varlevel, groups = groups,
  #                group_lvls = get_grouping_levels(groups))
  # Temporary: the level and data matrix of each column are also in
  # column_table; Mlvls (and the levels of the interactions below) are kept
  # until the functions that read Mlist$Mlvls use the column table.
  Mlvls <- get_datlvls(MX, groups, group_lvls = group_lvls)

  Mlvls <- setNames(paste0("M_", Mlvls), names(Mlvls))

  # identify interactions ------------------------------------------------------
  inter <- grep(":", colnames(MX), fixed = TRUE, value = TRUE)

  # if one element in an interaction is time-varying the interaction is
  # time-varying
  # The level of the interaction column itself (from the data) is included,
  # because an element may not be a column of the design matrix (e.g., in
  # `age:ns(day, df = 3)` without the main effect of `ns(day, df = 3)`); its
  # level is then unknown.
  if (length(inter) > 0) {
    minlvl <- sapply(inter, function(k) {
      lvls <- Mlvls[c(k, strsplit(k, ":")[[1L]])]
      names(which.min(group_lvls[gsub("M_", "", lvls)]))
    })
    Mlvls[inter] <- paste0("M_", minlvl)
  }

  # Split data matrix by variable level
  # This split has to be done by names(groups) since they are sorted by level.
  # As a consequence, higher levels (which contain the "(Intercept)" will
  # appear first in the linear predictor, and also in the output. Just looks
  # nicer this way.
  M <- sapply(
    paste0("M_", names(groups)),
    function(k) {
      MX[, Mlvls == k, drop = FALSE]
    },
    simplify = FALSE
  )

  # Temporary: the functions of variables are also in column_table; fcts_mis
  # (Mlist$trafos) and fcts_all are kept until the placement of the function
  # lines in the JAGS model (paste_computed_functions()), the quadrature part
  # of joint models (paste_trafos()) and the scaling (find_scalevars()) use the
  # column table.
  fcts_mis <- extract_fcts(
    fixed = fixed,
    data,
    random = random,
    auxvars = auxvars,
    complete = FALSE,
    dsgn_mat_lvls = Mlvls
  )
  fcts_all <- extract_fcts(
    fixed = fixed,
    data,
    random = random,
    auxvars = auxvars,
    complete = TRUE,
    dsgn_mat_lvls = Mlvls
  )

  if (any(fcts_mis$type %in% c("ns", "bs"))) {
    errormsg("Splines are currently not implemented for incomplete variables.")
  }

  # !!! Error message that will be needed when splines are implemented
  # if (any(fcts_mis$type %in% c("ns")))
  # errormsg("Natural cubic splines are not implemented for incomplete
  #           variables.
  # Please use B-splines (using %s) instead.", dQuote("bs()"))

  # * interactions -------------------------------------------------------------
  # Temporary: the interactions are also in column_table; this list is kept
  # until the scaling (find_scalevars()), the joint-model code and the check
  # for coxph models in get_model1_info() use the column table. It is matched
  # without the columns added for the parts of computed interactions, which
  # these functions do not know, so that it stays as before.
  added <- column_table$column[column_table$added]
  interactions <- match_interaction(
    inter,
    lapply(M, function(m) m[, !colnames(m) %in% added, drop = FALSE])
  )

  # scaling --------------------------------------------------------------------
  scale_pars <- mapply(
    get_scale_pars,
    mat = M,
    groups = groups[gsub("M_", "", names(M))],
    MoreArgs = list(
      scale_vars = scale_vars,
      refs = refs,
      fcts_all = fcts_all,
      interactions = interactions,
      data = data
    ),
    SIMPLIFY = FALSE
  )

  # * set computed columns NA --------------------------------------------------
  # the dummy variables, functions and interactions of incomplete variables
  # are computed in JAGS from the (imputed) variables; the table of columns
  # says which these are
  for (k in names(M)) {
    computed <- column_table$computed & column_table$matrix == k
    M[[k]][, column_table$column[computed]] <- NA
  }

  # column names of the linear predictors for all models -----------------------
  lp_colnames <- get_linpred_columns(
    fixed,
    random,
    data,
    models,
    refs = refs,
    data_structure = data_structure,
    auxvars = auxvars
  )

  lp_cols <- lapply(lp_colnames, function(cols) {
    Mcols <- if (!is.null(M)) {
      sapply(
        M,
        function(x) c(na.omit(match(cols, colnames(x)))),
        simplify = FALSE
      )
    }

    cml <- sapply(
      names(Mcols)[sapply(Mcols, length) > 0],
      function(i) {
        setNames(Mcols[[i]], colnames(M[[i]])[Mcols[[i]]])
      },
      simplify = FALSE
    )

    cml[sapply(cml, length) > 0]
  })

  # get the linear predictor variables that have non-proportional effects in
  # cumulative logit models
  lp_nonprop <- get_nonprop_lp(
    nonprop,
    dsgn_mat_lvls = Mlvls,
    data,
    refs,
    fixed,
    lp_cols
  )

  # reduce the design matrices to the correct rows, according to their levels
  for (k in names(M)) {
    M[[k]] <- M[[k]][
      match(
        unique(groups[[gsub("M_", "", k)]]),
        groups[[gsub("M_", "", k)]]
      ),
      ,
      drop = FALSE
    ]
  }

  nranef <- get_nranef(random = random, data = data)
  rd_vcov <- check_rd_vcov(rd_vcov = rd_vcov, nranef = nranef)

  list(
    data = data,
    fixed = fixed,
    random = random,
    models = models,
    M = M,
    Mlvls = Mlvls,
    idvar = idvar,
    groups = groups,
    group_lvls = group_lvls,
    N = sapply(groups, function(x) length(unique(x))),
    timevar = timevar,
    auxvars = auxvars,
    refs = refs,
    lp_cols = lp_cols,
    lp_nonprop = lp_nonprop,
    rev = rev,
    interactions = interactions,
    trafos = fcts_mis,
    fcts_all = fcts_all,
    ppc = ppc,
    shrinkage = shrinkage,
    df_basehaz = df_basehaz,
    rd_vcov = rd_vcov,
    scale_pars = scale_pars,
    outcomes = outcomes,
    terms_list = terms_list,
    column_table = column_table
  )
}


#' Re-create the full `Mlist` from a "JointAI" object
#' @param object object of class "JointAI"
#' @keywords internal
get_Mlist <- function(object) {
  if (!(inherits(object, "JointAI") || inherits(object, "JointAI_errored"))) {
    errormsg(
      "%s must be of class %s or %s.",
      dQuote("object"),
      dQuote("JointAI"),
      dQuote("JointAI_errored")
    )
  }

  c(
    object[c("data", "models", "fixed", "random")],
    object$Mlist,
    list(M = object$data_list[paste0("M_", names(object$Mlist$group_lvls))])
  )
}
