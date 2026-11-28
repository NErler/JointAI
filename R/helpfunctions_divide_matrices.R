# survival data ----------------------------------------------------------------

# used in divide_matrices (2020-06-09)
reformat_longsurvdata <- function(data, fixed, random, timevar, idvar) {
  # merge the event times into the observation times of a time-varying covariate
  # - data: the original data, with separate columns for the survival event,
  #         survival time, longitudinal follow-up time ("timevar") and
  #         longitudinal covariates
  # - fixed: list of fixed effects formulas
  # - random: list of random effects formulas
  # - timevar: name of the time variable for the time-varying covariates
  # - idvar: vector of id (grouping) variables

  # identify groups and group levels
  groups <- get_groups(idvar, data)
  group_lvls <- get_grouping_levels(groups)

  # gather names of outcomes of survival models
  survinfo <- extract_outcomes_list(fixed)[grepl("^Surv\\(", fixed)]

  # identify levels of all variables in the data
  datlvls <- get_datlvls(data, groups)

  # if there are multiple survival variables and some time-varying variables
  if (length(survinfo) > 0L && any(datlvls[unlist(survinfo)] != "lvlone")) {
    surv_lvls <- sapply(survinfo, function(x) {
      lvls <- datlvls[unlist(x)]
      if (length(unique(lvls)) > 1L) {
        errormsg("The event time and status do not have the same level.")
      }

      unique(lvls)
    })

    longlvls <- names(group_lvls)[group_lvls < min(group_lvls[surv_lvls])]

    # check if there are time-varying covariates in the survival models
    haslong <- lvapply(names(survinfo), function(k) {
      covar_lvls <- datlvls[all_vars(remove_lhs(fixed[[k]]))]
      any(covar_lvls %in% longlvls)
    })

    if (any(haslong)) {
      # error message if timevar is missing (there is an additional error
      # message in JM_imp, but not for coxph_imp)
      if (is.null(timevar)) {
        errormsg(
          "For survival models with time-varying covariates the
                 argument %s needs to be specified.",
          dQuote("timevar")
        )
      }

      survtimes <- cvapply(survinfo[haslong], "[[", 1L)

      datsurv <- unique(subset(data, select = c(idvar, unique(survtimes))))
      if (length(unique(survtimes)) > 1L) {
        datsurv <- reshape(
          datsurv,
          direction = "long",
          varying = unique(survtimes),
          v.names = timevar,
          idvar = unique(surv_lvls),
          times = names(survtimes)[duplicated(survtimes)],
          timevar = "eventtime"
        )
      } else {
        names(datsurv)[names(datsurv) == unique(survtimes)] <- timevar
      }

      datlong <- subset(
        data,
        select = c(
          idvar,
          names(datlvls)[datlvls %in% longlvls]
        )
      )

      timedat <- merge(
        datlong,
        datsurv,
        by.y = c(idvar, timevar),
        by.x = c(idvar, timevar),
        all = TRUE
      )

      datbase <- unique(subset(
        data,
        select = names(datlvls)[datlvls %in% idvar]
      ))
      merge(timedat, datbase)
    } else {
      data
    }
  } else {
    data
  }
}


# used in divide_matrices (2020-06-09)
#TODO: add documentation
#TODO: refator this function
#TODO: check if there is sufficient unit tests
fill_locf <- function(data, fixed, random, auxvars, timevar, groups) {
  # fill in values of missing values in time-varying covariates in cox models
  # following the last-observation-carried-forward principle. If there are no
  # observed values before the first missing value, the first observation is
  # carried backwards.
  # - data: the re-formatted (using reformat_longsurvdata()) data
  # - fixed: list of fixed effects formulas
  # - random: list of random effects formulas (can be NULL)
  # - auxvars: formula of auxiliary variables (can be NULL)
  # - timevar: name of the time variable of the time-varying covariates
  # - groups: list of grouping information (as in Mlist)

  allvars <- all_vars(fixed, random, auxvars, timevar)

  # identify survival outcomes and the related variables
  is_surv <- grepl("^Surv\\(", fixed)
  survout <- extract_outcomes_list(fixed)[is_surv]

  # identify data levels
  datlvls <- get_datlvls(data[, allvars], groups)
  surv_lvl <- unique(datlvls[unlist(survout)])

  # identify covariates in the survival models (only the survival formulas,
  # wherever they are in the list)
  covars <- unique(
    unlist(lapply(fixed[is_surv], function(fmla) {
      all_vars(remove_lhs(fmla))
    }))
  )

  # identify which of the covariates are time-varying
  longvars <- intersect(covars, names(datlvls)[datlvls == "lvlone"])

  if (length(longvars) == 0L) {
    return(data)
  }

  # add a variable identifying the original ordering of the rows in the data
  # (needed because otherwise "groups" would not fit any more after sorting)
  # and sort the data by the time variable
  data$rowiddd <- seq_len(nrow(data))
  data <- data[order(data[[timevar]]), ]

  # split the data by patient, and fill in values in the time-varying variables
  datlist <- lapply(split(data, data[surv_lvl]), function(x) {
    for (k in longvars) {
      # identify which values are missing and which are observed.
      isna <- which(is.na(x[k]))
      isobs <- which(!is.na(x[k]))

      # if there are both missing and observed values, find out which is the
      # last observed value before a missing value
      lastobs <- if (any(isna) & any(isobs)) {
        ivapply(isna, function(i) {
          if (any(isobs < i)) {
            max(isobs[isobs < i])
          } else if (any(isobs > i)) {
            min(isobs[isobs > i])
          } else {
            errormsg(
              "There are no observed values of %s for %s. When using
                     last observation carried forward to model time-varying
                     covariates at least one value has to be observed.",
              dQuote(k),
              paste(surv_lvl, "==", unique(x[surv_lvl]))
            )
          }
        })
      }

      if (length(lastobs) > 0L) x[isna, k] <- x[lastobs, k]
    }
    x
  })

  datnew <- do.call(rbind, datlist)

  # restore the original order of the rows and return the data without the
  # sorting column
  datnew <- datnew[order(datnew$rowiddd), ]
  subset(datnew, select = setdiff(names(datnew), "rowiddd"))
}


# outcome and covariate data ---------------------------------------------------
# * extract outcome data -------------------------------------------------------

# used in divide_matrices and get_models (2026-11-07)
#' Get the outcomes of the formulas and their model types
#'
#' Evaluates the outcome (left-hand side) of each fixed effects formula, names
#' the formulas by their outcome and sets the model type of each formula as its
#' attribute `type`: the analysis type for the first formula, `coxph`, `JM` or
#' `survreg` for survival outcomes, and a default type for the other outcomes.
#' Replaces `extract_outcome_data()` (kept for remiod in `deprecated.R`); the
#' groupings and their ranks are taken from `data_structure`.
#'
#' @param fixed a fixed effects formula or a list of such formulas
#' @param data a `data.frame`
#' @param data_structure the structure of the data, as obtained from
#'        [get_data_structure()]
#' @param analysis_type the type of the analysis model (character string,
#'        with the family as attribute for `glm` and `glmm`)
#'
#' @returns a list with elements
#'   * `fixed`: the list of formulas, named by their outcome, with the model
#'     type as attribute `type`,
#'   * `outcomes`: a list of `data.frame`s with the outcome values (factors as
#'     integer codes; time and status for survival outcomes),
#'   * `outnams`: the names of the outcome variables per formula.
#' @keywords internal
#'
get_outcome_data <- function(
  fixed,
  data,
  data_structure,
  analysis_type = NULL
) {
  fixed <- check_formula_list(fixed)

  groups <- data_structure$groups
  lvls <- data_structure$group_lvls

  outcomes <- outnams <- extract_outcomes_list(fixed)

  for (i in seq_along(fixed)) {
    # before the outcome is evaluated: `Surv()` may give an unrelated error
    check_surv_type(names(outnams[i]), data)

    if (
      survival::is.Surv(eval(parse(text = names(outnams[i])), envir = data))
    ) {
      outcomes[[i]] <- varname_to_modelframe(names(outnams[i]), data)

      if (any(is.na(outcomes[[i]]))) {
        errormsg("There are missing values in the survival time or status.")
      }

      names(outcomes[[i]]) <- idSurv(names(outnams[i]))[c("time", "status")]
      outcomes[[i]] <- as.data.frame(
        lapply(outcomes[[i]], factor_to_integer),
        check.names = FALSE
      )

      attr(fixed[[i]], "type") <- if (analysis_type == "coxph") {
        "coxph"
      } else if (analysis_type == "JM") {
        "JM"
      } else {
        "survreg"
      }
      names(fixed)[i] <- names(outnams[i])
    } else {
      outcomes[[i]] <- varname_to_modelframe(
        extract_lhs_string(fixed[[i]]),
        data
      )

      if (ncol(outcomes[[i]]) != 1L) {
        errormsg(
          "I expected a one-column response, but found the response has %s
          columns for outcome %s.",
          ncol(outcomes[[i]]),
          i
        )
      }
      nlev <- ivapply(outcomes[[i]], function(x) length(levels(x)))
      varlvl <- get_datlvls(outcomes[[i]], groups, group_lvls = lvls)

      if (i == 1L) {
        attr(fixed[[i]], "type") <- paste_analysis_type(analysis_type)
      } else {
        # the variable, not the one-column data.frame
        attr(fixed[[i]], "type") <- choose_default_model(
          outcomes[[i]][[1L]],
          lvls[varlvl],
          max(lvls)
        )
      }
      outcomes[[i]] <- as.data.frame(
        lapply(outcomes[[i]], factor_to_integer),
        check.names = FALSE
      )
      names(fixed)[i] <- outnams[i]
    }
  }
  list(fixed = fixed, outcomes = outcomes, outnams = outnams)
}


#' Choose default analysis model based on outcome and data level
#'
#' @param outcome outcome variable
#' @param lvl hierarchical level of the outcome variable
#' @param max_lvl maximum hierarchical level in the data
#' @return character string giving the default model type
#' @keywords internal

choose_default_model <- function(outcome, lvl, max_lvl) {
  nlev <- length(levels(outcome))

  if (!inherits(outcome, "factor")) {
    if (lvl < max_lvl) {
      "lmm"
    } else {
      "lm"
    }
  } else if (nlev == 2L) {
    if (lvl < max_lvl) {
      "glmm_binomial_logit"
    } else {
      "glm_binomial_logit"
    }
  } else if (inherits(outcome, "ordered")) {
    if (lvl < max_lvl) {
      "clmm"
    } else {
      "clm"
    }
  } else {
    if (lvl < max_lvl) {
      "mlogitmm"
    } else {
      "mlogit"
    }
  }
}

#' Paste analysis type with family information
#'
#' @param analysis_type character string, as created by the separate `*-imp()``
#'                      functions
#' @return character string with family and link information appended
#' @keywords internal
paste_analysis_type <- function(analysis_type) {
  if (isTRUE(analysis_type %in% c("glm", "lm"))) {
    paste(
      gsub("^lm$", "glm", analysis_type),
      tolower(attr(analysis_type, "family")$family),
      attr(analysis_type, "family")$link,
      sep = "_"
    )
  } else if (isTRUE(analysis_type %in% c("glme", "lme"))) {
    paste(
      gsub("^[g]*lme$", "glmm", analysis_type),
      tolower(attr(analysis_type, "family")$family),
      attr(analysis_type, "family")$link,
      sep = "_"
    )
  } else {
    analysis_type
  }
}

#' Convert a factor to an integer representation
#'
#' @param x a vector. If `x` is a factor it will be converted to integers as
#'          described below; otherwise `x` is returned unchanged.
#'
#' @return An integer vector when `x` is a factor, otherwise the original `x`.
#'
#' @note Used in `get_outcome_data()`.
#' @keywords internal

factor_to_integer <- function(x) {
  if (!inherits(x, "factor")) {
    return(x)
  }

  n_lvl <- length(levels(x))

  if (n_lvl == 2L) {
    # binary factors have values 0, 1
    as.integer(x) - 1L
  } else if (n_lvl > 2L) {
    # ordinal/multinomial factors have values 1, 2, 3, ...
    as.integer(x)
  } else {
    errormsg("Factor has less than two levels.")
  }
}


# * prep outcome data ----------------------------------------------------------
# used in divide_matrices (2020-06-09)
outcomes_to_mat <- function(outcomes) {
  # make a design matrix from the outcomes of a list of formulas
  # - outcomes: list produced by get_outcome_data()

  check_duplicate_outcomes(outcomes)

  outlist <- unlist(
    unname(lapply(outcomes$outcomes, as.list)),
    recursive = FALSE
  )

  data.matrix(as.data.frame(outlist, check.names = FALSE))
}


#' Check that no outcome is used in more than one model formula
#'
#' A variable can only be the outcome of one model (JAGS needs a directed
#' acyclic graph, and a copy of an outcome would count its information twice).
#' Gives an error when
#' 1. two parametric survival outcomes (`survreg`) have the same survival
#'    times (competing risks are not supported),
#' 2. the same variable (time, event indicator or other outcome) is used on the
#'    left hand side of more than one model formula,
#' 3. two different outcomes (other than event indicators) have identical
#'    values, e.g., a copy of an outcome.
#'
#' Event indicators are compared by name only, so that, e.g., two survival
#' outcomes without censoring are possible.
#'
#' Proportional hazards models (`coxph`, `JM`) may share the survival time:
#' with time-varying covariates, several survival outcomes are only possible
#' with the same time variable (`reformat_longsurvdata()` and
#' `get_data_list()` expect one), and with mutually exclusive event types this
#' gives a cause-specific hazards model. A shared time variable is counted only
#' once in checks 2 and 3. To be revisited when competing risks are
#' implemented (`Surv()` with an event indicator with more than two values).
#'
#' @param outcomes list produced by `get_outcome_data()`; uses the elements
#'   `outcomes` (a named list of data.frames, one per model formula; for
#'   survival outcomes the columns are time and event indicator) and `fixed`
#'   (the formulas, with attribute `"type"`)
#'
#' @return `NULL` (invisibly); called for the error.
#' @keywords internal
check_duplicate_outcomes <- function(outcomes) {
  types <- lapply(outcomes$fixed, attr, "type")
  is_survreg <- types %in% "survreg"
  is_ph <- types %in% c("coxph", "JM")

  # values to compare: integer and double values count as identical
  value_key <- function(x) {
    if (is.numeric(x) || is.logical(x)) as.numeric(x) else as.character(x)
  }

  # 1. parametric survival outcomes with the same survival times
  times <- lapply(outcomes$outcomes[is_survreg], function(x) {
    value_key(x[[1L]])
  })
  same_time <- duplicated(times) | duplicated(times, fromLast = TRUE)
  if (any(same_time)) {
    errormsg(
      "The survival outcomes %s have the same survival times. Only one
      survival model per survival time is possible (competing risks are
      currently not supported).",
      paste_and(names(times)[same_time], dQ = TRUE)
    )
  }

  # collect the outcome columns: names of all columns (for check 2) and values
  # of all columns except event indicators (for check 3)
  colnams <- character(0L)
  values <- list()
  ph_times <- list()
  for (i in seq_along(outcomes$outcomes)) {
    out_i <- outcomes$outcomes[[i]]
    if (is_ph[i]) {
      # the time may be shared between proportional hazards models: the event
      # indicator is added here, the time below (once)
      colnams <- c(colnams, names(out_i)[2L])
      ph_times[[names(out_i)[1L]]] <- value_key(out_i[[1L]])
    } else {
      colnams <- c(colnams, names(out_i))
      cols <- if (is_survreg[i]) names(out_i)[1L] else names(out_i)
      for (col in cols) {
        values[[col]] <- value_key(out_i[[col]])
      }
    }
  }
  # shared times of proportional hazards models count once (by name and by
  # value)
  ph_times <- ph_times[!duplicated(ph_times)]
  colnams <- c(colnams, names(ph_times))
  values <- c(values, ph_times)

  # 2. the same variable on the left hand side of more than one formula
  d <- unique(colnams[duplicated(colnams)])
  if (length(d) == 1L) {
    errormsg(
      "You can only specify one model per outcome.
               The variable %s is used on the left hand side of more than one
               of the model formulas.",
      paste0(dQuote(d), collapse = ", ")
    )
  } else if (length(d) > 1L) {
    errormsg(
      "You can only specify one model per outcome.
               The variables %s are used on the left hand side of more than
               one of the model formulas.",
      paste0(dQuote(d), collapse = ", ")
    )
  }

  # 3. different outcomes with identical values (survival times and other
  # outcomes; event indicators are only compared by name, above)
  same_values <- duplicated(values) | duplicated(values, fromLast = TRUE)
  if (any(same_values)) {
    errormsg(
      "The outcomes %s have identical values. You can only specify one model
      per outcome, also when one outcome is a copy of another.",
      paste_and(names(values)[same_values], dQ = TRUE)
    )
  }

  invisible(NULL)
}

#' Create data.frame from variable term and data
#'
#' @param varname character string giving the variable name or model term
#' @param data a data.frame containing the variables mentioned in `varname`
#'
#' @return a `data.frame`
#' @keywords internal
#TODO: add unit tests
varname_to_modelframe <- function(varname, data) {
  varvec <- eval(parse(text = varname), envir = data)
  if (inherits(varvec, "Surv")) {
    mf <- as.data.frame.matrix(varvec, check.names = FALSE)
  } else {
    mf <- as.data.frame(varvec, check.names = FALSE)
    names(mf) <- varname
  }
  return(mf)
}

#' Check that a survival outcome is right-censored
#'
#' Gives an error for any other type of `Surv()` outcome, because the models in
#' JointAI assume right-censoring and use the first column of the survival
#' object as the time and the second as the event indicator.
#'
#' The type is derived from the call and not from `attr(Surv(...), "type")`:
#' `convert_variables()` turns a binary event indicator into a factor, and with
#' a factor `Surv()` ignores `type` and returns "mright" or "mcounting".
#'
#' @param lhs character string; the left hand side of a model formula. Anything
#'   that is not a call to `Surv()` is ignored.
#' @param data a `data.frame`; used to evaluate the argument `type`, in case it
#'   is not given as a character string.
#' @returns `NULL`, invisibly; called for the error.
#' @note Used in `get_outcome_data()`.
#' @keywords internal
check_surv_type <- function(lhs, data) {
  if (!grepl("^Surv\\(", lhs)) {
    return(invisible(NULL))
  }

  surv_call <- match.call(survival::Surv, str2lang(lhs))

  # abbreviated types are allowed, as in `Surv()`
  type <- eval(surv_call$type, envir = data)
  if (!is.null(type)) {
    all_types <- eval(formals(survival::Surv)$type)
    matched_type <- all_types[pmatch(type, all_types)]
    type <- if (is.na(matched_type)) type else matched_type
  }

  # Without `type`, `Surv()` chooses it by the number of time and event
  # arguments. The deprecated type "mstate" also depends on them: it is
  # right-censored without a start time.
  if (is.null(type) || identical(type, "mstate")) {
    has_start_time <- !is.null(surv_call$time2) && !is.null(surv_call$event)
    type <- if (has_start_time) "counting" else "right"
  }

  if (type != "right") {
    errormsg(
      "Only right-censored survival outcomes can be modelled, i.e., %s, but the
      outcome %s is of type %s.",
      dQuote("Surv(time, event)"),
      dQuote(lhs),
      dQuote(type)
    )
  }

  invisible(NULL)
}

# used in divide_matrices (2020-06-09)
prep_covoutcomes <- function(dat) {
  # re-code data to a data.matrix, turning factors to numeric values in the
  # manner required by JAGS (binary: 0,1, multivariate/ordinal: 1,2,3,...)
  # - dat: a data.frame containing the relevant variables

  nlev <- ivapply(dat, function(x) length(levels(x)))

  if (any(nlev > 2L)) {
    # ordinal/multinomial variables have values 1, 2, 3, ...
    dat[nlev > 2L] <- vapply(
      dat[nlev > 2L],
      as.integer,
      FUN.VALUE = integer(nrow(dat))
    )
  }

  if (any(nlev == 2L)) {
    # binary variables have values 0, 1
    dat[nlev == 2L] <- vapply(
      dat[nlev == 2L],
      as.integer,
      FUN.VALUE = integer(nrow(dat))
    ) -
      1L
  }

  data.matrix(dat)
}


# used in divide_matrices and get_matgk (2026-11-28)
#' Code the binary factors in a design matrix as 0/1
#'
#' JAGS needs binary variables coded as 0/1 and other categorical variables as
#' 1, 2, ... (as [prep_covoutcomes()] codes the factors that have a model).
#' `model_matrix_combi()` adds factors that are variables of a model frame
#' (e.g., complete factors without a model that are auxiliary variables or
#' only used in a function) with `data.matrix()`, which codes them as 1, 2, ...
#' also when they are binary. Their columns are re-coded here, so that all
#' factor columns of the data matrices are coded in the same way.
#'
#' @param mat a design matrix, as obtained from `model_matrix_combi()`
#' @param data the `data.frame` that the design matrix was created from
#'
#' @returns `mat`, with the columns of binary factors coded as 0/1
#' @keywords internal
#'
recode_binary_factor_columns <- function(mat, data) {
  # the columns that are a factor variable of the data with two categories
  is_binary_factor <- vapply(
    colnames(mat),
    function(x) is.factor(data[[x]]) && nlevels(data[[x]]) == 2L,
    logical(1L)
  )

  # data.matrix() codes them 1, 2
  mat[, is_binary_factor] <- mat[, is_binary_factor] - 1
  mat
}


# * model matrix combi ---------------------------------------------------------

# used in divide_matrices and get_matgk (2020-06-10)
model_matrix_combi <- function(fmla, data, terms_list, refs) {
  # list of model.frames
  mf_list <- lapply(terms_list, model.frame, data = data, na.action = na.pass)

  mats <- mapply(
    function(object, data, contr) {
      # get the subset of contrast matrices corresponding to the current formula
      # to avoid warning messages
      covars <- cvapply(
        attr(
          terms(remove_lhs(object)),
          "variables"
        )[-1L],
        deparse,
        width.cutoff = 500L
      )
      contr_list <- contr[intersect(covars, names(contr))]

      # obtain the model matrix using the pre-specified contrast matrices
      model.matrix(object, data, contrasts.arg = contr_list)
    },
    object = fmla,
    data = mf_list,
    MoreArgs = list(contr = lapply(refs, attr, "contr_matrix")),
    SIMPLIFY = FALSE
  )

  desgn_mat <- mats[[1L]]

  if (length(mats) > 1L) {
    for (i in seq_along(mats)[-1L]) {
      desgn_mat <- cbind(
        desgn_mat,
        mats[[i]][,
          setdiff(
            colnames(mats[[i]]),
            colnames(desgn_mat)
          ),
          drop = FALSE
        ]
      )

      if (length(setdiff(colnames(mf_list[[i]]), colnames(desgn_mat))) > 0L) {
        # need to create matrix and check number of columns, because a spline
        # is one variable in the mf_list, but consists of multiple columns.
        # This gives an error when used in data.matrix(), and, moreover, is not
        # the point. We want to include the main effects (specifically for
        # factors) to enable the use some more unusual transformations.

        mf_mat <- mf_list[[i]][,
          setdiff(
            colnames(mf_list[[i]]),
            colnames(desgn_mat)
          ),
          drop = FALSE
        ]
        mf_mat <- mf_mat[,
          lvapply(mf_mat, function(k) {
            !inherits(k, c("matrix", "Surv"))
          }),
          drop = FALSE
        ]

        if (ncol(mf_mat) > 0L) {
          desgn_mat <- cbind(desgn_mat, data.matrix(mf_mat))
        }
      }
    }
  }

  desgn_mat
}


# used in divide_matrices (2020-06-10)
get_terms_list <- function(fmla, data) {
  fmla <- fmla[!lvapply(fmla, is.null)]

  fmla <- check_formula_list(fmla)

  # list of model.frames
  mf_list <- lapply(fmla, model.frame, data = data, na.action = na.pass)
  # list of term objects
  terms_list <- lapply(mf_list, terms)

  terms_list
}


# interactions -----------------------------------------------------------------

# used in divide_matrices (2020-03-04)
match_interaction <- function(inter, desgn_mat_list) {
  # match interaction terms to their separate elements and check if any of these
  # elements have missing values
  # - inter: character vector of interaction terms
  # - desgn_mat_list: list of design matrices of different levels

  desgn_mat_listnam <- nlapply(desgn_mat_list, colnames)

  out <- nlapply(inter, function(i) {
    elmts <- strsplit(i, ":")[[1L]]

    if (
      !any(
        is.na(c(
          match(i, unlist(desgn_mat_listnam)),
          ivapply(elmts, match, unlist(desgn_mat_listnam))
        ))
      )
    ) {
      # find matrix and column containing the interaction term
      inter_match <- sapply(names(desgn_mat_list), function(k) {
        if (!is.na(match(i, desgn_mat_listnam[[k]]))) {
          match(i, desgn_mat_listnam[[k]])
        }
      })

      # find matrices and columns of the elements
      elmt_match <- lapply(elmts, function(j) {
        sapply(names(desgn_mat_list), function(k) {
          if (!is.na(match(j, desgn_mat_listnam[[k]]))) {
            match(j, desgn_mat_listnam[[k]])
          }
        })
      })

      structure(
        list(
          interterm = unlist(inter_match),
          elmts = unlist(elmt_match)
        ),
        interaction = i,
        elements = elmts,
        has_NAs = if (
          any(lvapply(desgn_mat_list, function(x) {
            any(is.na(x[, elmts[elmts %in% colnames(x)]]))
          }))
        ) {
          TRUE
        } else {
          FALSE
        }
      )
    }
  })

  if (any(!lvapply(out, is.null))) {
    out[!lvapply(out, is.null)]
  }
}


# linear predictor -------------------------------------------------------------

# used in divide_matrices (2026-11-07)
#' Get the columns of the linear predictor of each model
#'
#' For each model (the models of the formulas and the covariate models, in the
#' order of `models`), finds the names of the design-matrix columns of its
#' linear predictor. The covariate models use the covariate terms of all
#' formulas whose variables are on a higher level than, or the same level as,
#' the modelled variable, and which are not modelled before it. Replaces
#' `get_linpreds()` (kept for remiod in `deprecated.R`); the levels of the
#' variables and the ranks of the levels are taken from `data_structure`.
#'
#' @param fixed a list of fixed effects formulas (with model types)
#' @param random a list of random effects formulas
#' @param data a `data.frame`
#' @param models a named vector of the model types of all models, in the order
#'        of the sequence of models
#' @param refs a list of the reference categories (as obtained from
#'        `get_refs()`)
#' @param data_structure the structure of the data, as obtained from
#'        [get_data_structure()], with the table of variables
#'        ([get_variable_table()])
#' @param auxvars a formula of auxiliary variables, or `NULL`
#'
#' @returns a named list with, for each model, the names of the columns of its
#'   linear predictor (`NULL` if empty)
#' @keywords internal
#'
get_linpred_columns <- function(
  fixed,
  random,
  data,
  models,
  refs,
  data_structure,
  auxvars = NULL
) {
  # check if fixed is a list and otherwise convert it to a list
  fixed <- check_formula_list(fixed)

  # identify all variables involved and those variables that are covariates
  allvars <- all_vars(fixed, remove_grouping(random), auxvars)

  # in order to be able to include functions in the auxiliary variables,
  # extract the term labels from auxvars and build the formula used
  # to create the design matrices for the covariate models using these
  # term labels.
  auxterms <- if (!is.null(auxvars)) attr(terms(auxvars), "term.labels")

  covar_terms <- all_vars(remove_lhs(fixed), remove_grouping(random), auxterms)

  # the levels of all variables and the ranks of the levels
  lvl <- setNames(data_structure$variables[allvars, "level"], allvars)
  group_lvls <- data_structure$group_lvls

  # make a subset containing only covariates
  subdat <- subset(
    data,
    select = setdiff(allvars, unlist(extract_outcomes_list(fixed)))
  )

  contr_list <- lapply(refs, attr, "contr_matrix")

  # for each fixed effects (main model) formula, get the column names of the
  # design matrix of the fixed effects
  lp <- nlapply(fixed, function(fmla) {
    covars <- cvapply(
      attr(
        terms(remove_lhs(fmla)),
        "variables"
      )[-1L],
      deparse,
      width.cutoff = 500L
    )

    contr_list0 <- contr_list[intersect(covars, names(contr_list))]

    if (attr(fmla, "type") %in% c("clm", "clmm", "coxph", "JM")) {
      # for ordinal and cox models, exclude the intercept
      colnam <- colnames(
        model.matrix(fmla, data, contrasts.arg = contr_list0)
      )[-1L]
      if (length(colnam) > 0L) colnam
    } else {
      colnames(model.matrix(fmla, data, contrasts.arg = contr_list0))
    }
  })

  #  for all models that are not specified in fixed
  #  - identify if an intercept is needed (no intercept for ordinal and cox)
  #  - generate a RHS formula
  for (out in names(models)[!names(models) %in% names(fixed)]) {
    nointercept <- models[out] %in% c("clmm", "clm", "coxph")

    # identify variables that have
    # - level higher than the level of the outcome, or
    # - the same level (note: the same level name, not just the same value in
    #   the hierarchy. This is important in case of crossed random effects
    #   where two levels may have the same value in the hierarchy, but then
    #   the model should only include covariates from the same level, but not
    #   from the crossed level).
    relvars <- group_lvls[lvl[colnames(subdat)]] > group_lvls[lvl[out]] |
      lvl[colnames(subdat)] == lvl[out]

    testdat <- subset(subdat, select = relvars & (colnames(subdat) != out))

    keep_terms <- lvapply(covar_terms, function(k) {
      check_effect <- try(model.frame(paste0("~", k), testdat), silent = TRUE)
      !inherits(check_effect, "try-error") &
        all_vars(formula(paste("~", k))) %in% names(testdat)
    })

    covar_terms <- covar_terms[keep_terms]

    fmla <- as.formula(
      paste0(
        out,
        " ~ ",
        switch(
          as.character(length(covar_terms) == 0L),
          "TRUE" = "1",
          "FALSE" = paste0(covar_terms, collapse = " + ")
        ),
        if (nointercept) "-1"
      )
    )

    # get the names of the columns of the corresponding design matrix
    lp[[out]] <- colnames(
      model.matrix(
        fmla,
        subdat,
        contrasts.arg = contr_list[intersect(
          all_vars(remove_lhs(fmla)),
          names(contr_list)
        )]
      )
    )

    # if the linear predictor is empty, create an empty object, to make the
    # subsequent code work in any case
    if (is.null(lp[[out]])) {
      lp <- c(lp, setNames(list(NULL), out))
    }

    subdat <- subset(subdat, select = -c(get(out)))
  }
  lp
}


get_nonprop_lp <- function(nonprop, dsgn_mat_lvls, data, refs, fixed, lp_cols) {
  # get the linear predictors of covariates with non-proportional effects in
  # cumulative logit (mixed) models

  # if there are no non-proportional effects (default, and always the case for
  # all other model types)
  if (is.null(nonprop)) {
    return(NULL)
  }

  if (is.null(names(nonprop))) {
    if (length(fixed) == 1L && inherits(nonprop, "formula")) {
      nonprop <- list(nonprop)
      names(nonprop) <- names(fixed)
    } else if (length(fixed) == 1L && inherits(nonprop, "list")) {
      names(nonprop) <- names(fixed)
    } else {
      errormsg(
        "Please provide a named list of formulas to the argument %s,
              where the names refer to the response variables of the ordinal
              models to which the provided formulas correspond.",
        dQuote("nonprop")
      )
    }
  }

  lapply(names(nonprop), function(k) {
    propvars <- cvapply(
      names(unlist(unname(lp_cols[[k]]))),
      replace_dummy,
      refs
    )
    if (any(!all_vars(nonprop[[k]]) %in% propvars)) {
      errormsg(
        "All variables that have non-proportional effect (specified via the
        argument %s also need to be part of the main model formula.",
        dQuote("nonprop")
      )
    }
  })

  # get the list of contrast matrices from refs
  contr_list <- lapply(refs, attr, "contr_matrix")

  # for each element of nonprop (i.e., per ordinal outcome):
  nlapply(nonprop, function(fmla) {
    if (!inherits(fmla, "formula")) {
      errormsg(
        "Covariates with non-proportional effects should be specified as
               one-sided formula."
      )
    }

    # select the correct subset of the contrast matrices
    contr_list0 <- contr_list[intersect(all_vars(fmla), names(contr_list))]
    # get the column names of the design matrix
    nam <- colnames(
      model.matrix(fmla, data = data, contrasts.arg = contr_list0)
    )[-1L]

    # divide the names by the hierarchical level of the variable
    nlapply(unique(dsgn_mat_lvls), function(k) {
      intersect(nam, names(dsgn_mat_lvls)[dsgn_mat_lvls == k])
    })
  })
}


#' Outcomes that do not vary within the grouping of their random effects
#'
#' A model with random effects for a grouping variable needs an outcome that
#' varies within the groups. An outcome that is constant within the groups
#' (e.g., a variable on the level of the subjects with `(1 | id)`) has one
#' value per group, and its random effects for this grouping cannot be
#' estimated. Without this check, the JAGS model had an empty linear predictor
#' (JAGS error) or, for multinomial mixed models, no covariates and no random
#' effects at all.
#'
#' Survival outcomes are not checked: in survival models with time-varying
#' covariates, the random-effects part specifies the subjects. Missing values
#' of the outcome are ignored.
#'
#' @param fixed named list of fixed effects formulas.
#' @param random list of random effects formulas, with the same names as
#'   `fixed` (elements can be `NULL`).
#' @param data the data.
#'
#' @returns `NULL`, invisibly; called for the error.
#' @keywords internal
check_outcome_varies_within_groups <- function(fixed, random, data) {
  for (k in names(fixed)) {
    lhs <- fixed[[k]][[2L]]
    is_surv <- is.call(lhs) && identical(lhs[[1L]], as.name("Surv"))
    if (is_surv || is.null(random[[k]])) {
      next
    }

    for (group in extract_grouping(random[[k]])) {
      for (outcome in all.vars(lhs)) {
        observed <- !is.na(data[[outcome]])
        if (!any(observed)) {
          next
        }

        # number of different values of the outcome per group
        n_values <- tapply(
          data[[outcome]][observed],
          data[[group]][observed],
          function(x) length(unique(x))
        )

        if (all(n_values <= 1L, na.rm = TRUE)) {
          errormsg(
            "The outcome %s does not vary within %s, so its model cannot have
            random effects for %s.",
            dQuote(outcome),
            dQuote(group),
            dQuote(group)
          )
        }
      }
    }
  }

  invisible(NULL)
}
