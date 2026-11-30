# Coding of factors in the data matrices. JAGS needs binary variables as 0/1
# (e.g., dbern()) and other categorical variables as 1, 2, ... (e.g.,
# dcat()). All factor columns of the data matrices are coded this way, also
# complete factors that have no model and only come in as variables of a model
# frame (e.g., auxiliary variables).

test_that("a complete binary factor without a model is coded 0/1", {
  # set-up: B1 (binary) and O1 (three categories) are complete and only
  # auxiliary variables, so they have no model
  fit <- lme_imp(
    y ~ C1 + (1 | id),
    auxvars = ~ B1 + O1,
    data = longDF,
    n.adapt = 0,
    n.iter = 0,
    mess = FALSE
  )

  # one row per subject (B1 and O1 are on the level of id), in the order of
  # the subjects in the data
  M <- fit$data_list$M_id
  subjects <- longDF[match(unique(longDF$id), longDF$id), ]

  # binary: 0/1; three categories: 1, 2, 3
  expect_equal(unname(M[, "B1"]), as.integer(subjects$B1) - 1)
  expect_equal(unname(M[, "O1"]), as.integer(subjects$O1))
})


test_that("a binary factor is coded 0/1 with and without a model", {
  # set-up: B2 is incomplete (it has a model), B1 is complete and auxiliary
  # (no model)
  fit <- lm_imp(
    y ~ C1 + B2,
    auxvars = ~B1,
    data = wideDF,
    n.adapt = 0,
    n.iter = 0,
    mess = FALSE
  )
  M <- fit$data_list$M_lvlone

  expect_setequal(na.omit(M[, "B2"]), c(0, 1))
  expect_setequal(M[, "B1"], c(0, 1))
})


test_that("as.numeric() of a binary factor is 1/2 at the quadrature points", {
  # set-up: a joint model with a function of the time-varying binary factor
  # ascites (incomplete, so it has a model and is coded 0/1) in the survival
  # model; the function is computed in JAGS in the data matrix M_lvlone and,
  # for the survival model, at the quadrature points of time in M_lvlonegk
  pbc <- PBC[PBC$id %in% unique(PBC$id)[1:60], ]
  fit <- suppressWarnings(JM_imp(
    list(
      Surv(futime, status != "censored") ~ age + I(as.numeric(ascites) * 2),
      chol ~ day + (1 | id),
      ascites ~ day + (1 | id)
    ),
    timevar = "day",
    data = pbc,
    n.adapt = 0,
    n.iter = 0,
    mess = FALSE
  ))

  # the JAGS syntax that computes the function, in M_lvlone and in M_lvlonegk
  column <- match(
    "I(as.numeric(ascites) * 2)",
    colnames(fit$data_list$M_lvlone)
  )
  model_lines <- trimws(strsplit(fit$jagsmodel, "\n", fixed = TRUE)[[1L]])
  data_line <- grep(
    paste0("^M_lvlone\\[i, ", column, "\\] <-"),
    model_lines,
    value = TRUE
  )
  gk_line <- grep(
    paste0("^M_lvlonegk\\[ii, ", column, ", k\\] <-"),
    model_lines,
    value = TRUE
  )

  # check that both compute the same: as.numeric() gives 1/2 as in R, i.e.,
  # the 0/1 coded factor + 1 (after writing the quadrature indices as those
  # of the data matrix)
  expect_length(data_line, 1L)
  expect_length(gk_line, 1L)
  expect_match(data_line, "+ 1)", fixed = TRUE)
  expect_identical(
    gsub("M_lvlonegk\\[ii, ([0-9]+), k\\]", "M_lvlone[i, \\1]", gk_line),
    data_line
  )
})
