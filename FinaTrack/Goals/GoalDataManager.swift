//
//  GoalDataManager.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 24/06/2025.
//

//This class manages the list of goals throughout the app. 
class GoalDataManager {
    static let shared = GoalDataManager()
    private init() {}
    
    //Goals are stored in an array then added to a goals list by the function
    var goals: [Goal] = []
    func addGoal(_ goal: Goal) {
        goals.append(goal)
    }
}
